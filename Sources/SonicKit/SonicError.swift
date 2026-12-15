// What the user reads when the voice stream fails: plain words, the fix, and
// short enough to be shown whole.
import Foundation

/// A failure of the Nova Sonic voice stream or of the vision call.
public struct SonicError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// What to do about it: renew (an expected limit), auth (the sign-in),
    /// retry (a passing fault) or fatal (trying again cannot help).
    enum Action: Sendable, Equatable { case renew, auth, retry, fatal }

    let action: Action
    public let description: String

    init(_ action: Action, _ text: String) {
        self.action = action
        self.description = SonicText.fit(text)
    }

    public var errorDescription: String? { description }
}

/// A failed WebSocket upgrade, as the dialler saw it.
enum SonicDialError: Error, Equatable {
    /// The endpoint answered with this HTTP status instead of upgrading.
    case status(Int)
    /// The host name could not be looked up: offline, or a Region that does not exist.
    case unknownHost
    case timedOut
    case unreachable
}

enum SonicText {
    static let regions = ["us-east-1", "us-west-2", "eu-north-1", "ap-northeast-1"]
    /// Errors are written to fit this, so the app can show them whole.
    static let maxMessage = 280
    static let dropped = "The Nova Sonic voice stream dropped. Check the network connection, then start again."
    static let regionList = regions.dropLast().joined(separator: ", ") + " and " + regions.last!

    /// `text` whole within `limit`: cut after a sentence if one ends in time, else after a word.
    static func fit(_ text: String, limit: Int = maxMessage) -> String {
        let flat = Array(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        guard flat.count > limit else { return String(flat) }
        let head = Array(flat[..<limit])
        if let stop = lastIndex(of: ". ", in: head), stop >= limit / 2 { return String(head[...stop]) }
        guard let cut = head.lastIndex(of: " "), cut > 0 else { return String(head[..<(limit - 1)]) + "…" }
        var kept = Array(head[..<cut])
        while let last = kept.last, " ,;:(".contains(last) { kept.removeLast() }
        return String(kept) + "…"
    }

    /// The last `limit` characters of `text`, starting at a word.
    static func newest(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let tail = Array(text.suffix(limit))
        guard let cut = tail.firstIndex(of: " "), cut < tail.count - 1 else { return String(tail) }
        return String(tail[(cut + 1)...])
    }

    private static func lastIndex(of pair: String, in characters: [Character]) -> Int? {
        let wanted = Array(pair)
        guard characters.count >= wanted.count else { return nil }
        for start in stride(from: characters.count - wanted.count, through: 0, by: -1)
        where Array(characters[start..<start + wanted.count]) == wanted { return start }
        return nil
    }

    static func regionText(_ region: String) -> String {
        "Nova Sonic is not available in the Region \(region). It runs in \(regionList): choose one of them in the settings."
    }

    /// An ARN would push the fix out of the message.
    private static func short(_ model: String) -> String { model.count <= 60 ? model : "this model" }

    /// An exception frame in plain words, with the fix.
    static func explain(_ kind: String, _ message: String, region: String, model: String) -> SonicError {
        let (k, m) = (kind.lowercased(), message.lowercased())
        let model = short(model)
        if k == "modeltimeoutexception" {
            return SonicError(.renew, "The voice session reached its 8-minute limit and could not be renewed. Start again.")
        }
        if k == "validationexception", m.contains("timed out waiting for audio") {
            return SonicError(.renew, "The voice session was quiet for too long and could not be renewed. Start again.")
        }
        if k == "validationexception", m.contains("voiceid") {
            // "Received invalid id: 'x'. Please check AWS documentation for valid voiceIds."
            let asked = message.components(separatedBy: "'").dropFirst().first.map { "'\($0)'" } ?? "that"
            let known = NovaSonicSession.voices.map(\.id).joined(separator: ", ")
            return SonicError(.fatal, "Nova Sonic has no voice called \(asked). Choose one of these in the settings: \(known).")
        }
        if k == "validationexception", m.contains("model identifier") {
            return SonicError(
                .fatal, "Bedrock does not know the model '\(model)' in \(region). Use \(NovaSonicSession.defaultModel).")
        }
        if m.contains("access to the model") || m.contains("model access") {
            return SonicError(
                .fatal,
                "This AWS account cannot use \(model) yet. Open the Amazon Bedrock console, find Nova Sonic in the "
                    + "model catalog and request access, then start again.")
        }
        let refused = [
            "accessdeniedexception", "expiredtokenexception", "unrecognizedclientexception", "invalidsignatureexception",
            "incompletesignatureexception",
        ]
        if refused.contains(k) {
            return SonicError(
                .auth,
                "AWS refused the Nova Sonic voice stream. Check that the AWS sign-in has not expired (`aws sso login`), "
                    + "that the identity is allowed the IAM action bedrock:InvokeModel on \(model), and that the account "
                    + "has access to the model in the Amazon Bedrock console.")
        }
        if k == "throttlingexception" || k == "servicequotaexceededexception" {
            return SonicError(
                .retry,
                "Too many Nova Sonic sessions are open in this account and Region (the default limit is 20). "
                    + "Close the others, or ask AWS for a higher quota, then start again.")
        }
        if k == "validationexception" { return SonicError(.retry, "Nova Sonic rejected a message: \(message)") }
        return SonicError(.retry, "Nova Sonic had a problem (\(kind.isEmpty ? "unknown" : kind)): \(message)")
    }

    /// A failed WebSocket upgrade in plain words. The Region is only said to
    /// lack the model when its endpoint answered and said so (404). A name
    /// that cannot be looked up is a network fault like any other, worth
    /// retrying; the Region name is mentioned with it only when it is not a
    /// known one.
    static func explainDial(_ error: Error, region: String, model: String, host: String, workedBefore: Bool = false) -> SonicError {
        let unknownRegion = !regions.contains(region) && !workedBefore
        let model = short(model)
        switch error as? SonicDialError {
        case .status(404):
            if unknownRegion { return SonicError(.fatal, regionText(region)) }
            return SonicError(
                .fatal, "Bedrock in \(region) has no Nova Sonic voice stream for '\(model)'. Use \(NovaSonicSession.defaultModel).")
        case .status(401), .status(403): return explain("AccessDeniedException", "", region: region, model: model)
        case .status(429): return explain("ThrottlingException", "", region: region, model: model)
        case .status(let status):
            return SonicError(
                .retry, "Bedrock answered HTTP \(status) when opening the Nova Sonic voice stream. Try again in a moment.")
        case .unknownHost where unknownRegion:
            return SonicError(
                .fatal,
                "Cannot reach \(host). Check the network connection and the Region name: Nova Sonic runs in \(regionList).")
        case .timedOut:
            return SonicError(.retry, "Timed out reaching \(host). Check the network connection, then start again.")
        default:
            return SonicError(.retry, "Cannot reach \(host). Check the network connection, then start again.")
        }
    }
}
