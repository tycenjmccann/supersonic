// Credential lookup order and caching. Offline: fake keys from the AWS
// documentation, temp files in place of ~/.aws, a fake AWS CLI.
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

/// A stand-in for the Mac's AWS setup: a temp folder for the two files and
/// a recorded, scripted AWS CLI. No real credentials can leak into a test.
final class FakeAWS: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private var commands: [[String]] = []
    private var variables: [String: String] = [:]
    private var answer: (@Sendable ([String]) -> CLIOutput?)?

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sonickit-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var calls: [[String]] { lock.withLock { commands } }

    func set(_ name: String, _ value: String?) { lock.withLock { variables[name] = value } }

    func write(config: String? = nil, credentials: String? = nil) {
        if let config { try? config.write(to: folder.appendingPathComponent("config"), atomically: true, encoding: .utf8) }
        if let credentials {
            try? credentials.write(to: folder.appendingPathComponent("credentials"), atomically: true, encoding: .utf8)
        }
    }

    /// Install a fake `aws` that answers `export-credentials` with `answer`.
    func cli(_ answer: @escaping @Sendable ([String]) -> CLIOutput?) {
        let path = folder.appendingPathComponent("bin/aws").path
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        lock.withLock { self.answer = answer }
    }

    func cli(json: [String: Any]) {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        cli { _ in CLIOutput(status: 0, stdout: text, stderr: "") }
    }

    var environment: AWSEnvironment {
        var all = lock.withLock { variables }
        all["AWS_CONFIG_FILE"] = folder.appendingPathComponent("config").path
        all["AWS_SHARED_CREDENTIALS_FILE"] = folder.appendingPathComponent("credentials").path
        all["PATH"] = folder.appendingPathComponent("bin").path
        var environment = AWSEnvironment(variables: all, home: folder.path) { [weak self] executable, arguments in
            guard let self else { return nil }
            let answer = self.lock.withLock { () -> (@Sendable ([String]) -> CLIOutput?)? in
                self.commands.append([executable] + arguments)
                return self.answer
            }
            return answer?([executable] + arguments)
        }
        environment.cliDirectories = []
        return environment
    }

    func resolver(failureTTL: TimeInterval = 10) -> CredentialResolver {
        CredentialResolver(environment: { [self] in environment }, failureTTL: failureTTL)
    }
}

@Suite(.timeLimit(.minutes(1))) struct CredentialTests {
    let defaults = AWSSettings()

    @Test func profileFilesAreReadForTheNamedProfile() throws {
        let aws = FakeAWS()
        aws.write(
            config: "[profile work]\nregion = eu-west-1\n[default]\nregion = us-west-2\n",
            credentials: "[work]\naws_access_key_id = \(exampleKey)\naws_secret_access_key = \(exampleSecret)\n")
        let resolver = aws.resolver()
        #expect(throws: AWSError.self) { try resolver.resolve(defaults) }  // the default profile has no keys
        let found = try resolver.resolve(AWSSettings(profile: "work"))
        #expect(found.accessKey == exampleKey && found.secretKey == exampleSecret && found.source == "the keys of the profile work")
    }

    @Test func staticProfileKeysAreUsedAsTheyAreWithoutTheAWSCLI() throws {
        // The credentials file wins over the config file, the session token
        // comes along, and no `aws` process is started for keys that are already there.
        let aws = FakeAWS()
        aws.write(
            config: "[default]\naws_access_key_id = AKIACONFIGEXAMPLE\naws_secret_access_key = config-secret\n",
            credentials:
                "[default]\naws_access_key_id = \(exampleKey)\naws_secret_access_key = \(exampleSecret)\naws_session_token = file-token\n"
        )
        aws.cli(json: ["AccessKeyId": "ASIACLIEXAMPLE", "SecretAccessKey": "cli-secret"])
        let resolver = aws.resolver()
        let found = try resolver.resolve(defaults)
        #expect(found.accessKey == exampleKey && found.secretKey == exampleSecret && found.sessionToken == "file-token")
        #expect(found.expiresAt == nil && aws.calls.isEmpty)
        // Keys that are only in the config file are found there.
        aws.write(credentials: "")
        resolver.forget()
        #expect(try resolver.resolve(defaults).accessKey == "AKIACONFIGEXAMPLE" && aws.calls.isEmpty)
    }

    @Test func halfAKeyPairIsNotCredentials() {
        let aws = FakeAWS()
        aws.write(credentials: "[default]\naws_access_key_id = \(exampleKey)\n")
        let resolver = aws.resolver()
        #expect(throws: AWSError.self) { try resolver.resolve(defaults) }
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)  // exported without its secret
        resolver.forget()
        #expect(throws: AWSError.self) { try resolver.resolve(defaults) }
    }

    @Test func exportedKeysComeFirstWhenNoProfileIsNamed() throws {
        let aws = FakeAWS()
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        aws.set("AWS_SESSION_TOKEN", "session")
        aws.cli(json: ["AccessKeyId": "ASIACLIEXAMPLE", "SecretAccessKey": "cli-secret"])
        let found = try aws.resolver().resolve(defaults)
        #expect(found.accessKey == exampleKey && found.sessionToken == "session" && found.source == "the keys in AWS_ACCESS_KEY_ID")
        #expect(aws.calls.isEmpty)
    }

    @Test func aRoleProfileFallsThroughToTheAWSCLI() throws {
        let aws = FakeAWS()
        aws.write(
            config:
                "[profile role]\nrole_arn = arn:aws:iam::111122223333:role/x\naws_access_key_id = \(exampleKey)\naws_secret_access_key = \(exampleSecret)\n"
        )
        let expiry = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        aws.cli(json: ["Version": 1, "AccessKeyId": "ASIAEXAMPLE", "SecretAccessKey": "s", "SessionToken": "t", "Expiration": expiry])
        aws.set("AWS_PROFILE", "role")
        let resolver = aws.resolver()
        let found = try resolver.resolve(defaults)
        #expect(found.accessKey == "ASIAEXAMPLE" && found.sessionToken == "t" && found.source == "the AWS CLI, profile role")
        let cli = aws.folder.appendingPathComponent("bin/aws").path
        #expect(aws.calls == [[cli, "configure", "export-credentials", "--format", "process", "--profile", "role"]])
        #expect(try resolver.resolve(defaults) == found && aws.calls.count == 1)  // cached
        #expect(!found.expiring() && found.expiring(margin: 2 * 3600))
    }

    @Test func expiringCredentialsAreFetchedAgain() throws {
        let aws = FakeAWS()
        let stamps = [Date().addingTimeInterval(60), Date().addingTimeInterval(3600)]  // the first is inside the refresh margin
        let counter = Counter()
        aws.cli { _ in
            let when = ISO8601DateFormatter().string(from: stamps[min(counter.next(), 1)])
            return CLIOutput(status: 0, stdout: #"{"AccessKeyId": "A", "SecretAccessKey": "s", "Expiration": "\#(when)"}"#, stderr: "")
        }
        let resolver = aws.resolver()
        let first = try resolver.resolve(defaults)
        let second = try resolver.resolve(defaults)
        #expect(first.expiring() && !second.expiring() && first != second)
        // No profile named: the CLI is left to its own default chain.
        #expect(aws.calls.count == 2 && aws.calls.allSatisfy { !$0.contains("--profile") })
    }

    @Test func aNamedProfileBeatsExportedKeysButAWSProfileDoesNot() throws {
        let aws = FakeAWS()
        aws.write(credentials: "[work]\naws_access_key_id = AKIAWORKEXAMPLE\naws_secret_access_key = work-secret\n")
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        let resolver = aws.resolver()
        // Named in the app's settings: a choice, like `aws --profile`.
        #expect(try resolver.resolve(AWSSettings(profile: "work")).accessKey == "AKIAWORKEXAMPLE")
        // Only AWS_PROFILE in the shell: exported keys still win, as in the AWS CLI.
        aws.set("AWS_PROFILE", "work")
        #expect(try resolver.resolve(defaults).accessKey == exampleKey)
    }

    @Test func theProfileInTheSettingsBeatsAWSProfileAndEachProfileKeepsItsOwnKeys() throws {
        let aws = FakeAWS()
        aws.write(
            credentials: "[work]\naws_access_key_id = AKIAWORKEXAMPLE\naws_secret_access_key = work-secret\n"
                + "[shell]\naws_access_key_id = AKIASHELLEXAMPLE\naws_secret_access_key = shell-secret\n")
        aws.set("AWS_PROFILE", "shell")
        let resolver = aws.resolver()
        #expect(try resolver.resolve(defaults).accessKey == "AKIASHELLEXAMPLE")
        #expect(try resolver.resolve(AWSSettings(profile: "work")).accessKey == "AKIAWORKEXAMPLE")
        #expect(try resolver.resolve(defaults).accessKey == "AKIASHELLEXAMPLE")  // not the keys cached for `work`
        #expect(resolver.profileName(AWSSettings(profile: "work")) == "work" && resolver.profileName(defaults) == "shell")
        #expect(resolver.profileName(AWSSettings(profile: "  ")) == "shell")  // an empty name in the settings is no name
    }

    @Test func anAWSCLIThatMisbehavesIsAPlainMissingCredentialsError() {
        let outcomes: [(String, CLIOutput?)] = [
            ("timeout or cannot run", nil),
            ("not json", CLIOutput(status: 0, stdout: "not json", stderr: "")),
            ("no keys", CLIOutput(status: 0, stdout: #"{"Version": 1}"#, stderr: "")),
            ("not an object", CLIOutput(status: 0, stdout: "null", stderr: "")),
        ]
        for (name, outcome) in outcomes {
            let aws = FakeAWS()
            aws.cli { _ in outcome }
            #expect("\(name)") {
                try aws.resolver().resolve(defaults)
            } throws: { error in
                "\(error)".hasPrefix("No AWS sign-in was found for the profile default.")
            }
        }
    }

    @Test func anExpiryTheAWSCLIWroteInAnUnknownFormDoesNotLoseTheKeys() throws {
        let aws = FakeAWS()
        aws.cli(json: ["AccessKeyId": "ASIAEXAMPLE", "SecretAccessKey": "s", "SessionToken": "t", "Expiration": "in an hour"])
        let found = try aws.resolver().resolve(defaults)
        #expect(found.accessKey == "ASIAEXAMPLE" && found.sessionToken == "t" && found.expiresAt == nil)
        // The forms the AWS CLI does write are read, with and without fractions of a second.
        #expect(CredentialResolver.parseTime("2026-01-02T03:04:05+00:00") == Date(timeIntervalSince1970: 1_767_323_045))
        #expect(CredentialResolver.parseTime("2026-01-02T03:04:05Z") == Date(timeIntervalSince1970: 1_767_323_045))
        #expect(CredentialResolver.parseTime("2026-01-02T03:04:05.500Z") == Date(timeIntervalSince1970: 1_767_323_045.5))
    }

    @Test func aFailedLookupIsRememberedBriefly() {
        let aws = FakeAWS()
        aws.cli { _ in CLIOutput(status: 255, stdout: "", stderr: "Unable to locate credentials") }
        let resolver = aws.resolver()
        for _ in 0..<5 {  // a burst of requests runs the CLI once, not five times
            #expect(throws: AWSError.self) { try resolver.resolve(defaults) }
        }
        #expect(aws.calls.count == 1)
        resolver.forget()  // after `aws sso login` the next request looks again
        #expect(throws: AWSError.self) { try resolver.resolve(defaults) }
        #expect(aws.calls.count == 2)
    }

    @Test func aRememberedFailureIsDroppedWhenItsTimeIsUp() {
        let aws = FakeAWS()
        aws.cli { _ in CLIOutput(status: 255, stdout: "", stderr: "Unable to locate credentials") }
        let resolver = aws.resolver(failureTTL: 0)  // every remembered failure is already too old
        for _ in 0..<2 { #expect(throws: AWSError.self) { try resolver.resolve(defaults) } }
        #expect(aws.calls.count == 2)
    }

    @Test func forgetMakesTheNextRequestLookCredentialsUpAgain() throws {
        let aws = FakeAWS()
        let counter = Counter()
        aws.cli { _ in CLIOutput(status: 0, stdout: #"{"AccessKeyId": "ASIA\#(counter.next() + 1)EXAMPLE", "SecretAccessKey": "s"}"#, stderr: "") }
        let resolver = aws.resolver()
        #expect(try resolver.resolve(defaults).accessKey == "ASIA1EXAMPLE")
        #expect(try resolver.resolve(defaults).accessKey == "ASIA1EXAMPLE" && aws.calls.count == 1)
        resolver.forget()  // AWS refused them: the keys on disk were rotated
        #expect(try resolver.resolve(defaults).accessKey == "ASIA2EXAMPLE" && aws.calls.count == 2)
    }

    @Test func lookupsAtTheSameTimeRunTheAWSCLIOnce() async throws {
        let aws = FakeAWS()
        let release = DispatchSemaphore(value: 0)
        aws.cli { _ in
            _ = release.wait(timeout: .now() + 5)
            return CLIOutput(status: 0, stdout: #"{"AccessKeyId": "ASIAEXAMPLE", "SecretAccessKey": "s"}"#, stderr: "")
        }
        let resolver = aws.resolver()
        async let first = resolver.credentials(for: defaults)
        async let second = resolver.credentials(for: defaults)
        try await Task.sleep(nanoseconds: 150_000_000)  // both have had time to start their own lookup
        let raced = aws.calls.count
        release.signal()
        release.signal()
        let got = try await [first, second]
        #expect(raced == 1 && aws.calls.count == 1)  // the other waited, then took the answer of the first
        #expect(got[0] == got[1] && got[0].accessKey == "ASIAEXAMPLE")
    }

    @Test func forgetDoesNotWaitForALookupInProgress() async throws {
        let aws = FakeAWS()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        aws.cli { _ in
            started.signal()
            _ = release.wait(timeout: .now() + 5)
            return CLIOutput(status: 0, stdout: #"{"AccessKeyId": "A", "SecretAccessKey": "s"}"#, stderr: "")
        }
        let resolver = aws.resolver()
        async let lookup = resolver.credentials(for: defaults)
        #expect(wait(for: started))
        let before = Date()
        resolver.forget()  // the session calls it while a lookup may be running
        let waited = Date().timeIntervalSince(before)
        release.signal()
        _ = try await lookup
        #expect(waited < 1)
    }

    @Test func theLookupBlocksNeitherTheMainThreadNorSwiftsOwnThreads() async throws {
        // The first lookup may run the AWS CLI for seconds. It must not sit on
        // the main thread, nor on one of the few threads Swift runs every
        // task on (the audio and the voice stream would stall with it).
        let aws = FakeAWS()
        let onMain = Counter()
        let onSwiftsThreads = Counter()
        aws.cli { _ in
            if Thread.isMainThread { _ = onMain.next() }
            if String(cString: __dispatch_queue_get_label(nil)).contains("cooperative") { _ = onSwiftsThreads.next() }
            return CLIOutput(status: 0, stdout: #"{"AccessKeyId": "A", "SecretAccessKey": "s"}"#, stderr: "")
        }
        let resolver = aws.resolver()
        let found = try await Task { @MainActor in try await resolver.credentials(for: AWSSettings()) }.value
        #expect(found.accessKey == "A" && aws.calls.count == 1)
        #expect(onMain.value == 0 && onSwiftsThreads.value == 0)
    }

    @Test func missingCredentialsSayWhatToRunAndLeakNothing() {
        // The CLI's reason is its last line; warnings may come before it.
        let aws = FakeAWS()
        let stderr =
            "\nUserWarning: a newer version of the AWS CLI is available\nThe SSO session for account 111122223333 has expired. Run aws sso login.\n"
        aws.cli { _ in CLIOutput(status: 255, stdout: "", stderr: stderr) }
        #expect {
            try aws.resolver().resolve(AWSSettings(profile: "sso"))
        } throws: { error in
            let text = "\(error)"
            return text.contains("aws sso login --profile sso") && text.contains("aws configure --profile sso")
                && text.contains("has expired") && !text.contains("111122223333") && !text.contains("UserWarning")
        }
        // Without the AWS CLI on the Mac, the message says how to get it.
        let bare = FakeAWS()
        #expect {
            try bare.resolver().resolve(AWSSettings())
        } throws: { error in
            "\(error)".contains("`aws configure`") && "\(error)".contains("brew install awscli")
        }
    }

    @Test func theAWSCLIIsFoundOnThePathAndElseInTheUsualFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sonickit-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func tool(_ folder: String, _ mode: Int) -> String {
            let directory = root.appendingPathComponent(folder)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent("aws").path
            FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: mode])
            return path
        }
        let onPath = tool("bin", 0o755)
        let usual = tool("homebrew", 0o755)
        _ = tool("not-runnable", 0o644)
        var environment = AWSEnvironment(variables: ["PATH": root.appendingPathComponent("bin").path], home: root.path) { _, _ in nil }
        environment.cliDirectories = [root.appendingPathComponent("not-runnable").path, root.appendingPathComponent("homebrew").path]
        #expect(environment.findCLI() == onPath)
        environment.variables["PATH"] = root.appendingPathComponent("nothing-here").path  // the short PATH of an app started from Finder
        #expect(environment.findCLI() == usual)
        environment.cliDirectories = [root.appendingPathComponent("not-runnable").path]
        #expect(environment.findCLI() == nil)
        #expect(AWSEnvironment.live.cliDirectories == ["/opt/homebrew/bin", "/usr/local/bin"])
    }

    @Test func theRealRunnerStartsTheCLIWithoutAStdinAndReadsItsAnswer() throws {
        // A shell script stands in for `aws`: it fails if it is given a stdin
        // it can read from, and prints what it was asked.
        let aws = FakeAWS()
        let script = """
            #!/bin/sh
            if read line; then echo "stdin was open" >&2; exit 3; fi
            echo "{\\"AccessKeyId\\": \\"ASIASCRIPTEXAMPLE\\", \\"SecretAccessKey\\": \\"$*\\"}"
            """
        let path = aws.folder.appendingPathComponent("bin/aws").path
        FileManager.default.createFile(atPath: path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        var variables = aws.environment.variables
        variables["AWS_PROFILE"] = "scripted"
        let environment = AWSEnvironment.system(variables: variables, home: aws.folder.path)
        let resolver = CredentialResolver(environment: { environment })
        let found = try resolver.resolve(AWSSettings())
        #expect(found.accessKey == "ASIASCRIPTEXAMPLE")
        #expect(found.secretKey == "configure export-credentials --format process --profile scripted")
    }

    @Test func printingCredentialsHidesTheSecrets() {
        let credentials = AWSCredentials(accessKey: exampleKey, secretKey: exampleSecret, sessionToken: "session-token", source: "a test")
        var dumped = ""
        dump(credentials, to: &dumped)
        for text in ["\(credentials)", String(reflecting: credentials), dumped] {
            #expect(!text.contains(exampleSecret) && !text.contains("session-token") && !text.contains(exampleKey))
        }
    }

    @Test func profileNamesAreReadFromBothFiles() {
        let aws = FakeAWS()
        aws.write(
            config: """
                [default]
                region = us-west-2
                [profile zeta]
                sso_session = corp
                [sso-session corp]
                sso_region = us-east-1
                [profile Alpha]
                s3 =
                  max_concurrent_requests = 10
                [services local]
                """,
            credentials: "# a comment\n[work]\naws_access_key_id = \(exampleKey)\naws_secret_access_key = \(exampleSecret)\n[zeta]\n")
        #expect(AWSProfiles.names(in: aws.environment) == ["default", "Alpha", "work", "zeta"])  // names only, each once
        #expect(AWSProfiles.names(in: FakeAWS().environment) == [])  // no files at all
        // A value with a comment after it, and a nested setting that must not leak into the profile.
        let values = aws.environment.profileValues("Alpha")
        #expect(values["s3"] == "" && values["max_concurrent_requests"] == nil)
        #expect(IniFile(text: "[default]\nregion = us-east-1 # home\nKey=a=b\n").sections["default"] == ["region": "us-east-1", "key": "a=b"])
    }

    @Test func checkSaysInPlainWordsWhetherASignInWasFound() async {
        let aws = FakeAWS()
        aws.write(credentials: "[work]\naws_access_key_id = \(exampleKey)\naws_secret_access_key = \(exampleSecret)\n")
        let resolver = aws.resolver()
        let found = await AWSCredentials.check(AWSSettings(profile: "work"), resolver: resolver)
        #expect(found.found && found.message == "AWS sign-in found: the keys of the profile work.")
        let missing = await AWSCredentials.check(AWSSettings(profile: "other"), resolver: resolver)
        #expect(!missing.found && missing.message.contains("aws sso login --profile other"))
        #expect(!found.message.contains(exampleKey) && !missing.message.contains(exampleKey))
        // Temporary keys say how long they last.
        let cli = FakeAWS()
        cli.cli(json: [
            "AccessKeyId": "ASIAEXAMPLE", "SecretAccessKey": "s",
            "Expiration": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)),
        ])
        let temporary = await AWSCredentials.check(AWSSettings(), resolver: cli.resolver())
        #expect(temporary.found && temporary.message.contains("the AWS CLI, profile default") && temporary.message.contains("minutes"))
    }
}

/// Waiting on a semaphore is for threads; this keeps it out of async code's sight.
func wait(for semaphore: DispatchSemaphore, seconds: Double = 5) -> Bool {
    semaphore.wait(timeout: .now() + seconds) == .success
}

/// A thread-safe count for scripted answers.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// The count before this call.
    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }

    var value: Int { lock.withLock { count } }
}
