// AWS Signature Version 4 without an SDK: signed headers for plain HTTPS
// requests and presigned URLs for WebSocket endpoints that cannot take headers.
import CryptoKit
import Foundation

enum SigV4 {
    static let algorithm = "AWS4-HMAC-SHA256"
    static let emptyPayloadHash = sha256Hex(Data())

    static func sha256Hex(_ data: Data) -> String { Data(SHA256.hash(data: data)).hex }

    static func hmac(_ key: Data, _ message: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: key)))
    }

    static func signingKey(secret: String, date: String, region: String, service: String) -> Data {
        var key = Data(("AWS4" + secret).utf8)
        for part in [date, region, service, "aws4_request"] { key = hmac(key, part) }
        return key
    }

    /// The signing time as AWS writes it, always UTC whatever the Mac's time
    /// zone: ("20150830T123600Z", "20150830").
    static func stamp(unixSeconds: Int64) -> (amzDate: String, date: String) {
        var seconds = time_t(unixSeconds)
        var parts = tm()
        gmtime_r(&seconds, &parts)
        let date = String(format: "%04d%02d%02d", Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1, Int(parts.tm_mday))
        let time = String(format: "%02d%02d%02d", Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec))
        return ("\(date)T\(time)Z", date)
    }

    static func stamp(_ now: Date) -> (amzDate: String, date: String) {
        stamp(unixSeconds: Int64(now.timeIntervalSince1970.rounded(.down)))
    }

    /// `headers` (lower-cased) plus what authenticates the request. `host`,
    /// `content-type` and every `x-amz-*` header are signed. The result has no
    /// `host`: the HTTP client sets it, and it is signed in the form the
    /// client sends (lower case, no default port).
    static func signHeaders(
        method: String, url: String, headers: [String: String] = [:], body: Data, credentials: AWSCredentials,
        region: String, service: String, payloadHash: String? = nil, now: Date = Date()
    ) -> [String: String] {
        var out: [String: String] = [:]
        for (name, value) in headers { out[name.lowercased()] = value }
        let parts = SplitURL(url)
        let (amzDate, date) = stamp(now)
        out["x-amz-date"] = amzDate
        if !credentials.sessionToken.isEmpty { out["x-amz-security-token"] = credentials.sessionToken }
        var signable = out
        signable["host"] = parts.signedHost
        let signed = signable.keys.filter { $0 == "host" || $0 == "content-type" || $0.hasPrefix("x-amz-") }.sorted(by: bytesBefore)
        let canonical = [
            method.uppercased(),
            canonicalPath(parts.path),
            canonicalQuery(parseQuery(parts.query)),
            // Header values with the spaces at the ends trimmed and runs of spaces collapsed.
            signed.map { "\($0):\(signable[$0]!.split(whereSeparator: \.isWhitespace).joined(separator: " "))\n" }.joined(),
            signed.joined(separator: ";"),
            payloadHash ?? sha256Hex(body),
        ].joined(separator: "\n")
        let scope = "\(date)/\(region)/\(service)/aws4_request"
        let toSign = [algorithm, amzDate, scope, sha256Hex(Data(canonical.utf8))].joined(separator: "\n")
        let key = signingKey(secret: credentials.secretKey, date: date, region: region, service: service)
        let signature = hmac(key, toSign).hex
        out["authorization"] =
            "\(algorithm) Credential=\(credentials.accessKey)/\(scope), SignedHeaders=\(signed.joined(separator: ";")), Signature=\(signature)"
        return out
    }

    /// Query-string SigV4. Only `host` is signed. The signature is the last
    /// parameter, which is where the event signer of a stream reads its seed.
    static func presign(
        url: String, credentials: AWSCredentials, region: String, service: String, method: String = "GET",
        expires: Int = 300, now: Date = Date()
    ) -> String {
        let parts = SplitURL(url)
        let (amzDate, date) = stamp(now)
        let scope = "\(date)/\(region)/\(service)/aws4_request"
        var pairs = parseQuery(parts.query)
        pairs += [
            ("X-Amz-Algorithm", algorithm),
            ("X-Amz-Credential", "\(credentials.accessKey)/\(scope)"),
            ("X-Amz-Date", amzDate),
            ("X-Amz-Expires", String(expires)),
            ("X-Amz-SignedHeaders", "host"),
        ]
        if !credentials.sessionToken.isEmpty { pairs.append(("X-Amz-Security-Token", credentials.sessionToken)) }
        let query = canonicalQuery(pairs)
        let canonical = [
            method.uppercased(), canonicalPath(parts.path), query, "host:\(parts.signedHost)\n", "host", emptyPayloadHash,
        ].joined(separator: "\n")
        let toSign = [algorithm, amzDate, scope, sha256Hex(Data(canonical.utf8))].joined(separator: "\n")
        let key = signingKey(secret: credentials.secretKey, date: date, region: region, service: service)
        let signature = hmac(key, toSign).hex
        return "\(parts.scheme)://\(parts.authority)\(parts.path.isEmpty ? "/" : parts.path)?\(query)&X-Amz-Signature=\(signature)"
    }

    // MARK: Canonical forms

    private static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~".utf8)

    /// Percent-encode every byte that is not unreserved (or in `keep`).
    static func percentEncode(_ text: String, keep: String = "") -> String {
        let kept = Set(keep.utf8)
        var out = ""
        for byte in text.utf8 {
            if unreserved.contains(byte) || kept.contains(byte) {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// The path as sent, encoded once more: the rule for every service but
    /// S3. The `%3A` of a Bedrock model id is signed as `%253A`.
    static func canonicalPath(_ path: String) -> String {
        percentEncode(path.isEmpty ? "/" : path, keep: "/")
    }

    /// Sorted after encoding, as the signature is defined.
    static func canonicalQuery(_ pairs: [(String, String)]) -> String {
        let encoded = pairs.map { (percentEncode($0.0), percentEncode($0.1)) }
        let sorted = encoded.sorted { $0.0 == $1.0 ? bytesBefore($0.1, $1.1) : bytesBefore($0.0, $1.0) }
        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// Name and value of every query parameter, decoded. A parameter without
    /// a value is kept: it is part of the request and of what is signed.
    static func parseQuery(_ query: String) -> [(String, String)] {
        query.split(separator: "&", omittingEmptySubsequences: true).map { field in
            let halves = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (decode(String(halves[0])), halves.count > 1 ? decode(String(halves[1])) : "")
        }
    }

    private static func decode(_ text: String) -> String {
        let bytes = Array(text.replacingOccurrences(of: "+", with: " ").utf8)
        var out = [UInt8]()
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
                let byte = UInt8(String(decoding: bytes[index + 1...index + 2], as: UTF8.self), radix: 16)
            {
                out.append(byte)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Byte order, which is the order AWS sorts in (Swift's own string order
    /// follows Unicode rules).
    static func bytesBefore(_ left: String, _ right: String) -> Bool {
        left.utf8.lexicographicallyPrecedes(right.utf8)
    }
}

/// The parts of a URL, cut out of the text as written so that no library
/// re-encodes what is about to be signed.
struct SplitURL {
    let scheme: String
    /// Host and port as written.
    let authority: String
    let path: String
    let query: String
    /// The Host header as HTTP clients send it: lower case, no default port.
    let signedHost: String

    init(_ url: String) {
        var rest = Substring(url)
        if let mark = rest.range(of: "://") {
            scheme = String(rest[..<mark.lowerBound]).lowercased()
            rest = rest[mark.upperBound...]
        } else {
            scheme = "https"
        }
        if let hash = rest.firstIndex(of: "#") { rest = rest[..<hash] }
        let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? rest.endIndex
        authority = String(rest[..<authorityEnd])
        rest = rest[authorityEnd...]
        if let mark = rest.firstIndex(of: "?") {
            path = String(rest[..<mark])
            query = String(rest[rest.index(after: mark)...])
        } else {
            path = String(rest)
            query = ""
        }

        var host = Substring(authority)
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        var port: Int?
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {  // an IPv6 address keeps its brackets
            let after = host[host.index(after: close)...]
            if after.hasPrefix(":") { port = Int(after.dropFirst()) }
            host = host[...close]
        } else if let colon = host.lastIndex(of: ":") {
            port = Int(host[host.index(after: colon)...])
            host = host[..<colon]
        }
        let name = host.lowercased()
        let usual = ["https": 443, "wss": 443, "http": 80, "ws": 80][scheme]
        signedHost = (port == nil || port == usual) ? name : "\(name):\(port!)"
    }
}
