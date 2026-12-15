// The Nova Sonic events as they go over the wire. A model event is a JSON
// object, base64 inside `{"bytes": ...}`, inside an event-stream frame; what
// the client sends is then wrapped once more in a signed envelope.
import Foundation
import SuperSonicTypes

enum SonicWire {
    /// PCM16 mono in and out, the microphone's and the speaker's rate.
    static let rate = 24_000
    /// The signing name of Amazon Bedrock.
    static let service = "bedrock"
    static let maxResultCharacters = 8_000
    static let innerHeaders: [(String, EventHeaderValue)] = [
        (":event-type", .string("chunk")), (":content-type", .string("application/json")), (":message-type", .string("event")),
    ]
    /// What the model writes as text when a reply was cut short. Not speech.
    static let interruptedMark = #"{"interrupted":true}"#

    // MARK: Client to service

    /// One model event (JSON text) as the frame the service expects, before signing.
    static func pack(json: String) -> Data {
        let body = #"{"bytes":""# + Data(json.utf8).base64EncodedString() + #""}"#
        return EventStream.encode(headers: innerHeaders, payload: Data(body.utf8))
    }

    static func pack(_ event: JSONValue) -> Data { pack(json: event.json) }

    static func event(_ kind: String, _ body: JSONValue) -> JSONValue { ["event": [kind: body]] }

    /// Microphone audio. Built by hand: it goes out 25 to 50 times a second
    /// and nothing in it needs escaping.
    static func audioInput(prompt: String, content: String, pcm: Data) -> Data {
        pack(
            json: #"{"event":{"audioInput":{"promptName":"\#(prompt)","contentName":"\#(content)","content":"\#(pcm.base64EncodedString())"}}}"#
        )
    }

    static func textBlock(prompt: String, role: String, text: String, interactive: Bool) -> [JSONValue] {
        let name = UUID().uuidString.lowercased()
        return [
            event(
                "contentStart",
                [
                    "promptName": .string(prompt), "contentName": .string(name), "type": "TEXT", "interactive": .bool(interactive),
                    "role": .string(role), "textInputConfiguration": ["mediaType": "text/plain"],
                ]),
            event("textInput", ["promptName": .string(prompt), "contentName": .string(name), "content": .string(text)]),
            event("contentEnd", ["promptName": .string(prompt), "contentName": .string(name)]),
        ]
    }

    static func toolResultBlock(prompt: String, toolUseID: String, result: JSONValue) -> [JSONValue] {
        let name = UUID().uuidString.lowercased()
        return [
            event(
                "contentStart",
                [
                    "promptName": .string(prompt), "contentName": .string(name), "interactive": false, "type": "TOOL", "role": "TOOL",
                    "toolResultInputConfiguration": [
                        "toolUseId": .string(toolUseID), "type": "TEXT", "textInputConfiguration": ["mediaType": "text/plain"],
                    ],
                ]),
            event("toolResult", ["promptName": .string(prompt), "contentName": .string(name), "content": .string(resultText(result))]),
            event("contentEnd", ["promptName": .string(prompt), "contentName": .string(name)]),
        ]
    }

    /// A tool result as the text the model reads: a JSON object, cut to what one message may hold.
    static func resultText(_ result: JSONValue) -> String {
        var object = result
        if case .object = result {} else { object = ["result": result] }
        return String(object.json.prefix(maxResultCharacters))
    }

    /// End-of-speech patience from the silence the app wants to wait for.
    static func sensitivity(_ silenceMs: Int?) -> String {
        guard let silenceMs, silenceMs > 350 else { return "HIGH" }
        return silenceMs <= 500 ? "MEDIUM" : "LOW"
    }

    // MARK: Service to client

    /// A server frame as (kind, body). Exceptions come back as ("exception",
    /// {type, message}); a frame of any other shape than one named JSON
    /// object comes back as ("", null).
    static func unpack(_ message: EventMessage) -> (kind: String, body: JSONValue) {
        if message.isError {
            return ("exception", ["type": .string(message.kind), "message": .string(Scrub.errorText(message.payload))])
        }
        guard let encoded = message.json["bytes"] as? String, let data = Data(base64Encoded: encoded),
            let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
            let outer = parsed as? [String: Any]
        else { return ("", .null) }
        guard let inner = (outer["event"] ?? outer) as? [String: Any], !inner.isEmpty else { return ("", .null) }
        // The service sends one event per frame; should there ever be more, take the same one every time.
        guard let kind = inner.count == 1 ? inner.keys.first : inner.keys.sorted().first, let body = inner[kind] as? [String: Any]
        else { return ("", .null) }
        return (kind, JSONValue(any: body))
    }

    /// `usageEvent` as (input, output) tokens: the delta, since the app sums
    /// events; speech and text together. Anything that is not a count reads as zero.
    static func usage(_ body: JSONValue) -> (input: Int, output: Int) {
        func count(_ part: JSONValue?, _ key: String) -> Int {
            guard let value = part?[key]?.number, value > 0, value < 1e12 else { return 0 }
            return Int(value)
        }
        let delta = body["details"]?["delta"]
        let (input, output) = (delta?["input"], delta?["output"])
        return (
            count(input, "textTokens") + count(input, "speechTokens"), count(output, "textTokens") + count(output, "speechTokens")
        )
    }

    /// Cheap energy check on PCM16: is someone talking in this chunk?
    static func voiced(_ pcm: Data, threshold: Double = 0.01) -> Bool {
        let head = pcm.prefix(4800)  // the first 100 ms is plenty
        let samples = head.count / 2
        guard samples > 0 else { return false }
        var sum = 0.0
        var counted = 0
        head.withUnsafeBytes { raw in
            for index in stride(from: 0, to: samples, by: 4) {
                let value = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                sum += value * value
                counted += 1
            }
        }
        return (sum / Double(counted)).squareRoot() / 32768 > threshold
    }
}

extension JSONValue {
    /// What `JSONSerialization` returns, as a `JSONValue`.
    init(any: Any) {
        switch any {
        case let number as NSNumber:
            // JSON true and false arrive as the two CFBoolean objects; every other NSNumber is a number.
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map(JSONValue.init(any:)))
        case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }
}
