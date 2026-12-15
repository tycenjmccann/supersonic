// Finding AWS credentials the way the AWS CLI does, without an SDK. Nothing
// is ever written anywhere.
//
// Looked up in this order:
//   1. `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (plus `AWS_SESSION_TOKEN`),
//      unless a profile is named in `AWSSettings`: naming one is a choice made
//      on purpose, like `aws --profile`. `AWS_PROFILE` alone is not.
//   2. static keys of the profile in `~/.aws/credentials` or `~/.aws/config`
//   3. `aws configure export-credentials` from the AWS CLI, which covers IAM
//      Identity Center (SSO), assumed roles and `credential_process`
import Foundation
import SuperSonicTypes

/// AWS access keys for signing. Printing one never shows a secret.
public struct AWSCredentials: Sendable, Equatable {
    let accessKey: String
    let secretKey: String
    let sessionToken: String
    /// Where they came from, in words (never a value).
    public let source: String
    /// When temporary keys stop working.
    public let expiresAt: Date?

    init(accessKey: String, secretKey: String, sessionToken: String = "", source: String = "", expiresAt: Date? = nil) {
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.sessionToken = sessionToken
        self.source = source
        self.expiresAt = expiresAt
    }

    /// Within `margin` seconds of expiring (or past it).
    func expiring(margin: TimeInterval = CredentialResolver.refreshMargin, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt.addingTimeInterval(-margin)
    }
}

extension AWSCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "AWSCredentials(\(source.isEmpty ? "unknown source" : source))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["source": source]) }
}

/// The answer of `AWSCredentials.check`.
public struct AWSSignInCheck: Sendable, Equatable {
    /// True when keys were found. Whether AWS accepts them is only known once a request is made.
    public let found: Bool
    /// One plain sentence: where the sign-in came from, or what to run to get one.
    public let message: String
}

public extension AWSCredentials {
    /// Is there an AWS sign-in for these settings? Makes no request to AWS.
    /// It may run the AWS CLI, so it works off the calling thread.
    static func check(_ settings: AWSSettings) async -> AWSSignInCheck {
        await check(settings, resolver: .shared)
    }

    internal static func check(_ settings: AWSSettings, resolver: CredentialResolver) async -> AWSSignInCheck {
        do {
            let found = try await resolver.credentials(for: settings)
            var message = "AWS sign-in found: \(found.source)."
            if let expiresAt = found.expiresAt {
                let minutes = max(0, Int(expiresAt.timeIntervalSinceNow / 60))
                message = "AWS sign-in found: \(found.source), good for another \(minutes) minutes."
            }
            return AWSSignInCheck(found: true, message: message)
        } catch {
            return AWSSignInCheck(found: false, message: "\(error)")
        }
    }
}

/// Looks credentials up and keeps temporary ones until five minutes before
/// they expire.
final class CredentialResolver: @unchecked Sendable {
    static let shared = CredentialResolver()
    static let refreshMargin: TimeInterval = 300

    private let environment: @Sendable () -> AWSEnvironment
    /// A failed lookup is remembered this long, so a burst of requests
    /// without credentials does not run the AWS CLI once each.
    let failureTTL: TimeInterval
    private let lock = NSLock()  // guards the dictionaries; never held while the AWS CLI runs
    private let resolving = NSLock()  // one slow lookup at a time
    private var cache: [String: AWSCredentials] = [:]
    private var failed: [String: (at: TimeInterval, hint: String)] = [:]

    init(environment: @escaping @Sendable () -> AWSEnvironment = { .live }, failureTTL: TimeInterval = 10) {
        self.environment = environment
        self.failureTTL = failureTTL
    }

    /// The profile in use: the one named in the settings, else `AWS_PROFILE`, else `default`.
    func profileName(_ settings: AWSSettings) -> String {
        named(settings) ?? environment().nonEmpty("AWS_PROFILE") ?? "default"
    }

    /// Credentials for one request, looked up off the calling thread: the
    /// first lookup may run the AWS CLI for a second or more.
    func credentials(for settings: AWSSettings) async throws -> AWSCredentials {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try self.resolve(settings) })
            }
        }
    }

    /// The lookup itself. Blocks while the AWS CLI runs.
    func resolve(_ settings: AWSSettings) throws -> AWSCredentials {
        let environment = environment()
        if named(settings) == nil, let fromEnvironment = Self.fromEnvironment(environment) { return fromEnvironment }
        let profile = profileName(settings)
        if let cached = cached(profile) { return cached }
        resolving.lock()
        defer { resolving.unlock() }
        if let cached = cached(profile) { return cached }  // another thread may have just finished the same lookup
        let remembered = lock.withLock { failed[profile] }
        if let remembered, Self.uptime() - remembered.at < failureTTL {
            throw Self.missing(profile, hint: remembered.hint, environment: environment)
        }
        var hint = ""
        let explicit = named(settings) != nil || environment.nonEmpty("AWS_PROFILE") != nil
        let found = Self.fromFiles(profile, environment) ?? Self.fromCLI(profile, explicit: explicit, environment, hint: &hint)
        return try lock.withLock {
            guard let found else {
                failed[profile] = (Self.uptime(), hint)
                throw Self.missing(profile, hint: hint, environment: environment)
            }
            cache[profile] = found
            failed[profile] = nil
            return found
        }
    }

    /// Drop cached credentials and remembered failures (after AWS refuses the
    /// keys). Never waits for a lookup in progress.
    func forget() {
        lock.withLock {
            cache.removeAll()
            failed.removeAll()
        }
    }

    // MARK: The three sources

    private func named(_ settings: AWSSettings) -> String? {
        guard let profile = settings.profile?.trimmingCharacters(in: .whitespaces), !profile.isEmpty else { return nil }
        return profile
    }

    private func cached(_ profile: String) -> AWSCredentials? {
        let found = lock.withLock { cache[profile] }
        return found.flatMap { $0.expiring() ? nil : $0 }
    }

    static func fromEnvironment(_ environment: AWSEnvironment) -> AWSCredentials? {
        guard let key = environment.nonEmpty("AWS_ACCESS_KEY_ID"), let secret = environment.nonEmpty("AWS_SECRET_ACCESS_KEY") else {
            return nil  // half a key pair is not credentials
        }
        return AWSCredentials(
            accessKey: key, secretKey: secret, sessionToken: environment.variables["AWS_SESSION_TOKEN"] ?? "",
            source: "the keys in AWS_ACCESS_KEY_ID")
    }

    static func fromFiles(_ profile: String, _ environment: AWSEnvironment) -> AWSCredentials? {
        let values = environment.profileValues(profile)
        // A profile with role_arn names the keys to assume the role with, not the final ones.
        guard let key = values["aws_access_key_id"], let secret = values["aws_secret_access_key"], !key.isEmpty, !secret.isEmpty,
            values["role_arn"] == nil
        else { return nil }
        return AWSCredentials(
            accessKey: key, secretKey: secret, sessionToken: values["aws_session_token"] ?? "",
            source: "the keys of the profile \(profile)")
    }

    static func fromCLI(_ profile: String, explicit: Bool, _ environment: AWSEnvironment, hint: inout String) -> AWSCredentials? {
        guard let cli = environment.findCLI() else { return nil }
        var arguments = ["configure", "export-credentials", "--format", "process"]
        if explicit { arguments += ["--profile", profile] }  // else the CLI is left to its own default chain
        guard let done = environment.run(cli, arguments) else { return nil }
        guard done.status == 0 else {
            // The CLI's reason is its last line; warnings may come before it.
            let lines = done.stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if let last = lines.last(where: { !$0.isEmpty }) { hint = Scrub.scrub(last, limit: 200) }
            return nil
        }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(done.stdout.utf8))) as? [String: Any],
            let key = object["AccessKeyId"] as? String, let secret = object["SecretAccessKey"] as? String, !key.isEmpty,
            !secret.isEmpty
        else { return nil }
        // An expiry written in a form nobody knows does not lose the keys.
        let expiresAt = (object["Expiration"] as? String).flatMap(parseTime)
        return AWSCredentials(
            accessKey: key, secretKey: secret, sessionToken: object["SessionToken"] as? String ?? "",
            source: "the AWS CLI, profile \(profile)", expiresAt: expiresAt)
    }

    static func parseTime(_ text: String) -> Date? {
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func missing(_ profile: String, hint: String, environment: AWSEnvironment) -> AWSError {
        let flag = profile == "default" ? "" : " --profile \(profile)"
        var text = "No AWS sign-in was found for the profile \(profile). In Terminal, run `aws sso login\(flag)` "
            + "(IAM Identity Center) or `aws configure\(flag)` (access keys), then try again."
        if environment.findCLI() == nil {
            text += " The AWS CLI was not found: install it with `brew install awscli`."
        } else if !hint.isEmpty {
            text += " The AWS CLI said: \(hint)"
        }
        return AWSError(text)
    }

    private static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
