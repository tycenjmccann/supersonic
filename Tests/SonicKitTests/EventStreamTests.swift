// The event-stream wire format and the chained signatures of an outgoing
// stream, against bytes and signatures published by AWS.
import Foundation
import Testing

@testable import SonicKit

/// An event-stream frame around header bytes written out by hand, for frames
/// `EventStream.encode` cannot make.
func rawFrame(_ headers: [UInt8], _ payload: String = "") -> Data {
    var frame = Data()
    frame.append(bigEndian: UInt32(16 + headers.count + payload.utf8.count))
    frame.append(bigEndian: UInt32(headers.count))
    frame.append(bigEndian: CRC32.checksum(frame))
    frame.append(contentsOf: headers)
    frame.append(contentsOf: payload.utf8)
    frame.append(bigEndian: CRC32.checksum(frame))
    return frame
}

func decodeAll(_ data: Data) throws -> [EventMessage] {
    var decoder = EventStreamDecoder()
    return try decoder.feed(data)
}

@Suite(.timeLimit(.minutes(1))) struct EventStreamTests {
    @Test func frameLayoutIsTheDocumentedOne() throws {
        // 4 total length + 4 header length + 4 prelude CRC + 4 message CRC, nothing else.
        // The two checksums in these bytes are zlib's, not this code's.
        #expect(EventStream.encode(headers: []) == Data(hex: "000000100000000005c248eb7d98c8ff"))
        #expect(rawFrame([]) == EventStream.encode(headers: []))  // the helper of these tests builds the same bytes
    }

    @Test func framesMatchTheAWSTestVectors() throws {
        // Two frames of the event-stream test vectors the AWS SDKs share, byte for byte, both ways.
        let payload = Data("{'foo':'bar'}".utf8)
        var plain = Data([0x00, 0x00, 0x00, 0x1d, 0x00, 0x00, 0x00, 0x00, 0xfd, 0x52, 0x8c, 0x5a])
        plain.append(payload)
        plain.append(contentsOf: [0xc3, 0x65, 0x39, 0x36])
        var withHeader = Data([0x00, 0x00, 0x00, 0x3d, 0x00, 0x00, 0x00, 0x20, 0x07, 0xfd, 0x83, 0x96, 0x0c])
        withHeader.append(Data("content-type".utf8))
        withHeader.append(contentsOf: [0x07, 0x00, 0x10])
        withHeader.append(Data("application/json".utf8))
        withHeader.append(payload)
        withHeader.append(contentsOf: [0x8d, 0x9c, 0x08, 0xb1])

        #expect(EventStream.encode(headers: [], payload: payload) == plain)
        #expect(EventStream.encode(headers: [("content-type", .string("application/json"))], payload: payload) == withHeader)
        let first = try decodeAll(plain)
        #expect(first == [EventMessage(headers: [:], payload: payload)])
        let second = try decodeAll(withHeader)
        #expect(second == [EventMessage(headers: ["content-type": .string("application/json")], payload: payload)])
    }

    @Test func headerBytesAreTheDocumentedWireFormat() throws {
        // A round trip cannot see a mistake made the same way on both sides,
        // so the bytes are spelled out: name length, name, type, then the
        // value. Types: 0 true, 1 false, 2 byte, 3 short, 4 int, 5 long,
        // 6 bytes, 7 string, 8 timestamp in milliseconds, 9 uuid.
        let written = EventStream.encode(
            headers: [
                ("t", .bool(true)), ("f", .bool(false)), ("i", .integer(7)), ("l", .integer(1 << 31)),
                ("b", .bytes(Data([0, 1]))), ("s", .string("hi")), ("d", .date(Date(timeIntervalSince1970: 1))),
            ], payload: Data("{}".utf8))
        let expectedParts: [[UInt8]] = [
            [1, 0x74, 0], [1, 0x66, 1], [1, 0x69, 4, 0, 0, 0, 7], [1, 0x6c, 5, 0, 0, 0, 0, 0x80, 0, 0, 0],
            [1, 0x62, 6, 0, 2, 0, 1], [1, 0x73, 7, 0, 2, 0x68, 0x69], [1, 0x64, 8, 0, 0, 0, 0, 0, 0, 0x03, 0xe8],
        ]
        let expected = [UInt8](expectedParts.joined())
        #expect(written == rawFrame(expected, "{}"))

        let receivedParts: [[UInt8]] = [
            [1, 0x61, 0], [1, 0x62, 1], [1, 0x63, 2, 0xff], [1, 0x64, 3, 0xff, 0xfe], [1, 0x65, 4, 0xff, 0xff, 0xff, 0xfd],
            [1, 0x66, 5, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfc], [1, 0x67, 6, 0, 2, 0, 1],
            [1, 0x68, 7, 0, 2, 0x68, 0x69], [1, 0x69, 8, 0, 0, 0, 0, 0, 0, 0x03, 0xe8], [1, 0x6a, 9], Array(0..<16),
        ]
        let received = [UInt8](receivedParts.joined())
        let event = try #require(try decodeAll(rawFrame(received, "payload")).first)
        #expect(
            event.headers == [
                "a": .bool(true), "b": .bool(false), "c": .byte(-1), "d": .short(-2), "e": .int(-3), "f": .long(-4),
                "g": .bytes(Data([0, 1])), "h": .string("hi"), "i": .timestamp(1000),
                "j": .uuid("000102030405060708090a0b0c0d0e0f"),
            ])
        #expect(event.payload == Data("payload".utf8))
    }

    @Test func wholeNumbersAtTheEdgesOf32BitsKeepTheirValueAndSign() throws {
        let edges: [(String, Int64)] = [("a", -(1 << 31)), ("b", (1 << 31) - 1), ("c", 1 << 31), ("d", -(1 << 31) - 1), ("e", -1)]
        let event = try #require(try decodeAll(EventStream.encode(headers: edges.map { ($0.0, .integer($0.1)) })).first)
        for (name, value) in edges { #expect(event.headers[name]?.number == value, "\(name)") }
        #expect(event.headers["a"] == .int(Int32.min) && event.headers["c"] == .long(1 << 31))
    }

    @Test func theDecoderHandlesSplitAndJoinedFrames() throws {
        let frames = (0..<3).map { index in
            EventStream.encode(
                headers: [(":event-type", .string("e\(index)")), (":message-type", .string("event"))],
                payload: Data(#"{"i":\#(index)}"#.utf8))
        }
        let blob = frames.reduce(Data(), +)
        var decoder = EventStreamDecoder()
        var got: [EventMessage] = []
        for start in stride(from: 0, to: blob.count, by: 5) {  // arrives five bytes at a time
            got += try decoder.feed(blob.subdata(in: start..<min(start + 5, blob.count)))
        }
        #expect(got.map(\.kind) == ["e0", "e1", "e2"])
        #expect(got.map { $0.json["i"] as? Int } == [0, 1, 2])
        #expect(try decodeAll(blob).map(\.kind) == ["e0", "e1", "e2"])
    }

    @Test func exceptionEventsAndCorruption() throws {
        let frame = EventStream.encode(
            headers: [(":message-type", .string("exception")), (":exception-type", .string("throttlingException"))],
            payload: Data(#"{"message":"slow down"}"#.utf8))
        let event = try #require(try decodeAll(frame).first)
        #expect(event.isError && event.kind == "throttlingException" && event.message == "slow down")
        var broken = frame
        broken[broken.count - 1] ^= 0xFF
        #expect(throws: AWSError.self) { try decodeAll(broken) }
        #expect(throws: AWSError.self) { try decodeAll(Data(repeating: 0xFF, count: 16)) }
        #expect(EventMessage(headers: [:], payload: Data("not json".utf8)).json.isEmpty)
        #expect(EventMessage(headers: [:], payload: Data("[1, 2]".utf8)).json.isEmpty)  // JSON, but not an object
        // The other kind of failure frame: an error the service did not model.
        let unmodelled = EventStream.encode(headers: [
            (":message-type", .string("error")), (":error-code", .string("InternalFailure")), (":error-message", .string("boom")),
        ])
        let error = try #require(try decodeAll(unmodelled).first)
        #expect(error.isError && error.kind == "InternalFailure" && error.message == "boom")
    }

    @Test func aDamagedFrameIsRefusedWhereverTheDamageIs() throws {
        let frame = EventStream.encode(
            headers: [(":message-type", .string("event")), (":event-type", .string("contentBlockDelta"))],
            payload: Data(#"{"delta":{"text":"click 1 2"}}"#.utf8))
        #expect(try decodeAll(frame).count == 1)
        // Header length, prelude CRC, a header, the payload, the CRC.
        for position in [7, 9, 14, frame.count - 12, frame.count - 2] {
            var damaged = frame
            damaged[position] ^= 0x01
            #expect(throws: AWSError.self, "byte \(position)") { try decodeAll(damaged) }
        }
        // A total length that grew is caught by the prelude checksum, at once:
        // without it the reader would wait for a byte that never comes.
        var longer = frame
        longer.replaceSubrange(0..<4, with: withUnsafeBytes(of: UInt32(frame.count + 1).bigEndian) { Data($0) })
        #expect(throws: AWSError("corrupt frame in an AWS event stream")) { try decodeAll(longer) }
    }

    @Test func aFrameLengthTheStreamCouldNeverHoldIsRefusedAtOnce() throws {
        // Not buffered in the hope that 2 GB more will arrive: the prelude is
        // well formed (its checksum is right), only the length is absurd.
        func prelude(_ total: UInt32, _ headers: UInt32) -> Data {
            var data = Data()
            data.append(bigEndian: total)
            data.append(bigEndian: headers)
            data.append(bigEndian: CRC32.checksum(data))
            return data
        }
        #expect(throws: AWSError("corrupt frame in an AWS event stream")) {
            try decodeAll(prelude(1 << 31, 0) + Data(count: 4))
        }
        // The largest frame AWS sends (16 MB) is still only waited for.
        #expect(try decodeAll(prelude(UInt32(EventStream.maxFrame), 0) + Data(count: 4)).isEmpty)
        // Headers said to be longer than the frame has room for: here a bytes
        // header whose value would be the frame's own checksum.
        var inside: [UInt8] = [1, 0x6b, 6, 0, 8]
        inside.append(contentsOf: Array("abcd".utf8))
        var body = prelude(UInt32(16 + inside.count), UInt32(inside.count + 4))
        body.append(contentsOf: inside)
        body.append(bigEndian: CRC32.checksum(body))
        #expect(throws: AWSError("corrupt frame in an AWS event stream")) { try decodeAll(body) }
    }

    @Test func damagedHeadersInAWellFormedFrameAreRefused() throws {
        // The checksums are right, so only the header reader can catch these.
        let damaged: [(String, [UInt8])] = [
            ("short string", [1, 0x6b, 7, 0, 5, 0x61, 0x62]),  // says 5 bytes, has 2
            ("short bytes", [1, 0x6b, 6, 0, 5, 0x61, 0x62]),
            ("short uuid", [1, 0x6b, 9, 0, 0, 0, 0, 0, 0, 0, 0]),  // needs 16 bytes
            ("short int", [1, 0x6b, 4, 0, 0]),  // needs 4 bytes
            ("unknown type", [1, 0x6b, 0x0a, 0]),
            ("not utf-8", [1, 0x6b, 7, 0, 2, 0xff, 0xfe]),
            ("cut name", [5, 0x6b]),  // name longer than what is left, no type
        ]
        for (name, headers) in damaged {
            #expect(throws: AWSError.self, "\(name)") { try decodeAll(rawFrame(headers, "{}")) }
        }
        let good = try #require(try decodeAll(rawFrame([1, 0x6b, 7, 0, 2, 0x61, 0x62], "{}")).first)
        #expect(good.headers == ["k": .string("ab")])
    }
}

@Suite(.timeLimit(.minutes(1))) struct EventSignerTests {
    @Test func eventSignaturesMatchTheAWSSDKVector() {
        // The chained-signature test of the AWS SDK for Go v2 (aws/signer/v4,
        // TestStreamSigner_GetSignature): same keys, seed, messages and times.
        let credentials = AWSCredentials(accessKey: "AKID", secretKey: "SECRET")
        var prior = Data("foobarbazqux".utf8).hex
        let steps: [(String, Int64, String)] = [
            ("foo", 10, "e3a136405ec1152f62136742efd41f8639cd647a1cf21fab12aedb22cccd8999"),
            ("bar", 20, "92a6ad677e839d3003672cb2cefc71ef80d42e8cb300fefce0807e8398c74068"),
            ("baz", 30, "46d6660bd40f2ff5d6246a347895cabe7f4e89d9e1f4c6dad6dabdc801923be1"),
            ("", 30, "492bcb3e21de447c85f8a9bef6c0eb833e992e405b9b3584be84edaccc5aad18"),
        ]
        for (text, seconds, expected) in steps {
            prior = EventSigner.signature(
                credentials: credentials, region: "us-east-1", service: "transcribestreaming", prior: prior,
                headers: Data(text.utf8), payload: Data(text.utf8), unixSeconds: seconds)
            #expect(prior == expected)
        }
    }

    @Test func theSignerWrapsAndChains() throws {
        let seed = String(repeating: "ab", count: 32)
        var signer = EventSigner(credentials: exampleCredentials, region: "us-east-1", service: "bedrock", seed: seed)
        let inner = EventStream.encode(
            headers: [(":event-type", .string("chunk")), (":message-type", .string("event"))], payload: Data(#"{"bytes":"e30="}"#.utf8))
        let when = exampleTime.addingTimeInterval(0.123456)
        let envelope = try #require(try decodeAll(signer.sign(inner, now: when)).first)
        #expect(envelope.payload == inner)  // the real frame travels untouched inside the envelope
        #expect(envelope.headers[":date"] == .timestamp(1_440_938_160_123))
        // The signature covers the seed, the `:date` header as it is on the wire, and the frame.
        var dateHeader = Data([5])
        dateHeader.append(Data(":date".utf8))
        dateHeader.append(8)
        dateHeader.append(bigEndian: Int64(1_440_938_160_123))
        let expected = EventSigner.signature(
            credentials: exampleCredentials, region: "us-east-1", service: "bedrock", prior: seed, headers: dateHeader,
            payload: inner, unixSeconds: 1_440_938_160)
        #expect(envelope.headers[":chunk-signature"] == .bytes(Data(hex: expected)!) && signer.prior == expected)
        // The same frame signed again differs: it now covers the first signature.
        let second = try #require(try decodeAll(signer.sign(inner, now: when)).first)
        #expect(second.headers[":chunk-signature"] != envelope.headers[":chunk-signature"])
        let chained = EventSigner.signature(
            credentials: exampleCredentials, region: "us-east-1", service: "bedrock", prior: expected, headers: dateHeader,
            payload: inner, unixSeconds: 1_440_938_160)
        #expect(second.headers[":chunk-signature"]?.data?.hex == chained)
    }
}
