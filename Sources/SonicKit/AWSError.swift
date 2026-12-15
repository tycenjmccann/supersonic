import Foundation

/// A credentials, signing or framing problem, in plain words. Never holds a
/// key or an account id.
public struct AWSError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let description: String

    public init(_ description: String) { self.description = description }

    public var errorDescription: String? { description }
}

/// Making AWS error text safe to show.
enum Scrub {
    private static let account = try! NSRegularExpression(pattern: #"\b\d{12}\b"#)
    private static let keyID = try! NSRegularExpression(pattern: #"\b(?:AKIA|ASIA|AIDA|AROA|ABSK)[A-Za-z0-9+/=]{12,}"#)

    /// `text` with account ids and key ids masked, then cut to `limit`
    /// characters. Masking comes first: cut first, and the head of an id at
    /// the cut would stay readable.
    static func scrub(_ text: String, limit: Int = 400) -> String {
        var out = text
        for (pattern, mask) in [(account, "<account>"), (keyID, "<key>")] {
            out = pattern.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: mask)
        }
        return String(out.prefix(limit))
    }

    /// The message of an AWS JSON error body, scrubbed. AWS spells the field
    /// `message`, `Message` or leaves only `__type`.
    static func errorText(_ body: Data, limit: Int = 400) -> String {
        var text = String(decoding: body, as: UTF8.self)
        if let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            for key in ["message", "Message", "__type"] {
                if let value = object[key] as? String, !value.isEmpty {
                    text = value
                    break
                }
            }
        }
        return scrub(text, limit: limit)
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Bytes from hex text; nil when it is not hex.
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self.init(bytes)
    }
}
