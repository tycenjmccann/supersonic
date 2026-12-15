// What the credential lookup reads from the Mac: environment variables, the
// two AWS files and the AWS CLI. Gathered in one value so tests can stand in
// temp files and a fake CLI without touching the real ones.
import Foundation

struct CLIOutput: Sendable {
    var status: Int32
    var stdout: String
    var stderr: String
}

struct AWSEnvironment: Sendable {
    var variables: [String: String]
    var home: String
    /// An app started from Finder gets a short PATH; the CLI usually lives here.
    var cliDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]
    /// Runs the AWS CLI. Nil when it could not be run or did not finish in time.
    var run: @Sendable (_ executable: String, _ arguments: [String]) -> CLIOutput?

    /// This Mac as it is.
    static var live: AWSEnvironment { system(variables: ProcessInfo.processInfo.environment, home: NSHomeDirectory()) }

    /// Real files and a real `aws` process, with the given variables and home folder.
    static func system(variables: [String: String], home: String) -> AWSEnvironment {
        AWSEnvironment(variables: variables, home: home) { executable, arguments in
            runProcess(executable, arguments, variables: variables)
        }
    }

    var configFile: String { nonEmpty("AWS_CONFIG_FILE") ?? home + "/.aws/config" }
    var credentialsFile: String { nonEmpty("AWS_SHARED_CREDENTIALS_FILE") ?? home + "/.aws/credentials" }

    func nonEmpty(_ name: String) -> String? {
        guard let value = variables[name], !value.isEmpty else { return nil }
        return value
    }

    /// The `aws` executable: in PATH first, then in the usual folders.
    func findCLI() -> String? {
        let path = (variables["PATH"] ?? "").split(separator: ":").map(String.init)
        for folder in path + cliDirectories {
            let candidate = folder + "/aws"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// Settings of one profile; the credentials file wins over the config file.
    func profileValues(_ profile: String) -> [String: String] {
        var values = IniFile(path: configFile).sections[profile == "default" ? "default" : "profile \(profile)"] ?? [:]
        values.merge(IniFile(path: credentialsFile).sections[profile] ?? [:]) { _, fromCredentials in fromCredentials }
        return values
    }

    private static func runProcess(_ executable: String, _ arguments: [String], variables: [String: String]) -> CLIOutput? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // The CLI may start a helper named in the profile (`credential_process`);
        // with Finder's short PATH it would not be found.
        var environment = variables
        let folders = (variables["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin"].filter { !folders.contains($0) }
        environment["PATH"] = (folders + extra).joined(separator: ":")
        process.environment = environment
        // No stdin: a prompt (MFA) must fail, not wait for an answer nobody can give.
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // Read while it runs, so output larger than a pipe's buffer cannot stall it.
        let collected = OutputBox()
        let reading = DispatchGroup()
        for (pipe, isError) in [(out, false), (err, true)] {
            reading.enter()
            DispatchQueue.global(qos: .utility).async {
                collected.set(pipe.fileHandleForReading.readDataToEndOfFile(), isError: isError)
                reading.leave()
            }
        }
        if done.wait(timeout: .now() + 20) == .timedOut {
            process.terminate()
            return nil
        }
        _ = reading.wait(timeout: .now() + 2)
        let (stdout, stderr) = collected.get()
        return CLIOutput(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func set(_ data: Data, isError: Bool) {
        lock.withLock { if isError { err = data } else { out = data } }
    }

    func get() -> (String, String) {
        lock.withLock { (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self)) }
    }
}

/// The AWS files' format: `[section]` headers and `name = value` lines.
struct IniFile {
    var sections: [String: [String: String]] = [:]
    /// Section names in the order they appear.
    var order: [String] = []

    init(path: String) {
        // No file, or one that is not UTF-8 text: no profiles.
        let text = FileManager.default.contents(atPath: path).flatMap { String(data: $0, encoding: .utf8) }
        self.init(text: text ?? "")
    }

    init(text: String) {
        var current: String?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
                let name = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                current = name
                if sections[name] == nil {
                    sections[name] = [:]
                    order.append(name)
                }
                continue
            }
            // An indented line belongs to a nested setting (`s3 =` and the like): not ours.
            guard let section = current, raw.first?.isWhitespace != true, let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            // A comment after the value starts with a space and `#` or `;`.
            for mark in [" #", " ;", "\t#", "\t;"] {
                if let cut = value.range(of: mark) { value = value[..<cut.lowerBound].trimmingCharacters(in: .whitespaces) }
            }
            if !name.isEmpty { sections[section]?[name] = value }
        }
    }
}

/// The AWS profiles on this Mac, for the app's sign-in picker.
public enum AWSProfiles {
    /// Profile names found in `~/.aws/config` and `~/.aws/credentials` (or the
    /// files `AWS_CONFIG_FILE` and `AWS_SHARED_CREDENTIALS_FILE` name): names
    /// only, `default` first, the rest in alphabetical order.
    public static func names() -> [String] { names(in: .live) }

    static func names(in environment: AWSEnvironment) -> [String] {
        var found = Set<String>()
        for section in IniFile(path: environment.configFile).order {
            if section == "default" {
                found.insert(section)
            } else if section.hasPrefix("profile ") {
                found.insert(section.dropFirst("profile ".count).trimmingCharacters(in: .whitespaces))
            }  // `sso-session` and `services` sections are not profiles
        }
        for section in IniFile(path: environment.credentialsFile).order { found.insert(section) }
        found.remove("")
        let rest = found.subtracting(["default"]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return (found.contains("default") ? ["default"] : []) + rest
    }
}
