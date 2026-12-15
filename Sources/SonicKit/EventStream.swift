// The `application/vnd.amazon.eventstream` wire format: every message Amazon
// Bedrock sends or takes on a stream is one of these frames.
//
//   4 bytes total length | 4 bytes headers length | 4 bytes CRC of those 8
//   headers | payload | 4 bytes CRC of everything before it
import Foundation

/// A typed header value. Numbers are signed and big-endian on the wire.
enum EventHeaderValue: Equatable, Sendable {
    case bool(Bool)
    case byte(Int8)
    case short(Int16)
    case int(Int32)
    case long(Int64)
    case bytes(Data)
    case string(String)
    /// Milliseconds since 1970.
    case timestamp(Int64)
    /// 16 bytes, as hex.
    case uuid(String)

    /// A whole number in the smallest of the two sizes AWS clients write.
    static func integer(_ value: Int64) -> EventHeaderValue {
        if let small = Int32(exactly: value) { return .int(small) }
        return .long(value)
    }

    static func date(_ date: Date) -> EventHeaderValue {
        .timestamp(Int64((date.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var number: Int64? {
        switch self {
        case .byte(let value): return Int64(value)
        case .short(let value): return Int64(value)
        case .int(let value): return Int64(value)
        case .long(let value), .timestamp(let value): return value
        default: return nil
        }
    }

    var data: Data? {
        if case .bytes(let value) = self { return value }
        return nil
    }
}

/// One event-stream message: typed headers and a payload (usually JSON).
struct EventMessage: Equatable, Sendable {
    var headers: [String: EventHeaderValue]
    var payload: Data

    /// The event type, or the exception or error code of a failure frame.
    var kind: String {
        for name in [":event-type", ":exception-type", ":error-code"] {
            if let value = headers[name]?.string, !value.isEmpty { return value }
        }
        return ""
    }

    var isError: Bool {
        let type = headers[":message-type"]?.string
        return type == "exception" || type == "error"
    }

    /// The payload as a JSON object; empty when it is anything else.
    var json: [String: Any] {
        guard !payload.isEmpty, let object = try? JSONSerialization.jsonObject(with: payload) else { return [:] }
        return object as? [String: Any] ?? [:]
    }

    /// What a failure frame says. A modelled exception has a JSON body; an
    /// error the service did not model has only the `:error-message` header.
    var message: String {
        let body = json
        return (body["message"] as? String) ?? (body["Message"] as? String) ?? headers[":error-message"]?.string ?? ""
    }
}

enum EventStream {
    static let maxFrame = 16 * 1024 * 1024

    static func encodeHeader(_ name: String, _ value: EventHeaderValue) -> Data {
        var out = Data([UInt8(truncatingIfNeeded: name.utf8.count)])
        out.append(contentsOf: name.utf8)
        switch value {
        case .bool(let flag): out.append(flag ? 0 : 1)
        case .byte(let number):
            out.append(2)
            out.append(UInt8(bitPattern: number))
        case .short(let number):
            out.append(3)
            out.append(bigEndian: UInt16(bitPattern: number))
        case .int(let number):
            out.append(4)
            out.append(bigEndian: UInt32(bitPattern: number))
        case .long(let number):
            out.append(5)
            out.append(bigEndian: UInt64(bitPattern: number))
        case .bytes(let data):
            out.append(6)
            out.append(bigEndian: UInt16(truncatingIfNeeded: data.count))
            out.append(data)
        case .string(let text):
            out.append(7)
            out.append(bigEndian: UInt16(truncatingIfNeeded: text.utf8.count))
            out.append(contentsOf: text.utf8)
        case .timestamp(let milliseconds):
            out.append(8)
            out.append(bigEndian: UInt64(bitPattern: milliseconds))
        case .uuid(let hex):
            out.append(9)
            out.append(Data(hex: hex) ?? Data(count: 16))
        }
        return out
    }

    /// One frame. The headers go out in the order given.
    static func encode(headers: [(String, EventHeaderValue)], payload: Data = Data()) -> Data {
        var head = Data()
        for (name, value) in headers { head.append(encodeHeader(name, value)) }
        var frame = Data()
        frame.append(bigEndian: UInt32(16 + head.count + payload.count))
        frame.append(bigEndian: UInt32(head.count))
        frame.append(bigEndian: CRC32.checksum(frame))
        frame.append(head)
        frame.append(payload)
        frame.append(bigEndian: CRC32.checksum(frame))
        return frame
    }

    static func decodeHeaders(_ raw: [UInt8]) throws -> [String: EventHeaderValue] {
        let corrupt = AWSError("corrupt headers in an AWS event stream")
        var headers: [String: EventHeaderValue] = [:]
        var position = 0
        func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, position + count <= raw.count else { throw corrupt }
            defer { position += count }
            return raw[position..<position + count]
        }
        func number(_ count: Int) throws -> UInt64 {
            try take(count).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }
        while position < raw.count {
            let size = Int(try take(1).first!)
            guard let name = String(bytes: try take(size), encoding: .utf8) else { throw corrupt }
            let kind = try take(1).first!
            switch kind {
            case 0: headers[name] = .bool(true)
            case 1: headers[name] = .bool(false)
            case 2: headers[name] = .byte(Int8(bitPattern: UInt8(try number(1))))
            case 3: headers[name] = .short(Int16(bitPattern: UInt16(try number(2))))
            case 4: headers[name] = .int(Int32(bitPattern: UInt32(try number(4))))
            case 5: headers[name] = .long(Int64(bitPattern: try number(8)))
            case 8: headers[name] = .timestamp(Int64(bitPattern: try number(8)))
            case 6: headers[name] = .bytes(Data(try take(Int(try number(2)))))
            case 7:
                guard let text = String(bytes: try take(Int(try number(2))), encoding: .utf8) else { throw corrupt }
                headers[name] = .string(text)
            case 9: headers[name] = .uuid(Data(try take(16)).hex)
            default: throw AWSError("unknown header type in an AWS event stream")
            }
        }
        return headers
    }
}

/// Feed it bytes as they arrive; it returns each complete, checksummed message.
struct EventStreamDecoder {
    private var buffer: [UInt8] = []

    mutating func feed(_ data: Data) throws -> [EventMessage] {
        buffer.append(contentsOf: data)
        var messages: [EventMessage] = []
        while buffer.count >= 16 {
            let total = Int(word(0))
            let headLength = Int(word(4))
            // The prelude has its own checksum so that a damaged length is
            // caught at once, not waited on for bytes that never come.
            guard CRC32.checksum(buffer[0..<8]) == word(8), (16...EventStream.maxFrame).contains(total), headLength <= total - 16
            else { throw AWSError("corrupt frame in an AWS event stream") }
            guard buffer.count >= total else { break }
            let frame = Array(buffer[0..<total])
            buffer.removeFirst(total)
            let sum = frame[(total - 4)...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            guard CRC32.checksum(frame[0..<total - 4]) == sum else {
                throw AWSError("checksum mismatch in an AWS event stream")
            }
            let headers = try EventStream.decodeHeaders(Array(frame[12..<12 + headLength]))
            messages.append(EventMessage(headers: headers, payload: Data(frame[(12 + headLength)..<(total - 4)])))
        }
        return messages
    }

    private func word(_ offset: Int) -> UInt32 {
        buffer[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }
}

/// CRC-32 as zlib computes it (the checksum of the event-stream format).
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func checksum<Bytes: Sequence>(_ bytes: Bytes) -> UInt32 where Bytes.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = table
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func append<Number: FixedWidthInteger>(bigEndian value: Number) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
