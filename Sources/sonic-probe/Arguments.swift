import Foundation
import SuperSonicTypes

/// The command line: an optional first word, then `--name value` pairs and bare `--flags`.
struct Arguments {
    static let usage = """
        sonic-probe --wav <file> [--text "..."] [--renew-after <seconds>] [--barge <file>] [--drop] [--idle <seconds>]
                    [--renew-by <seconds>] [--hold-tool] [--then "..."] [--out <reply.wav>] [--region <name>] [--profile <name>]
                    [--voice <id>] [--model <id>] [--all-events]
        sonic-probe vision --image <jpeg> (--ask "<question>" | --point "<target>") [--model <id>] [--frame x,y,w,h] [--repeat <n>]
        sonic-probe voices [--only a,b] [--also c,d] [--region <name>]
        sonic-probe check

        Test speech: say -o x.aiff "What is the weather in Seattle?" && afconvert -f WAVE -d LEI16@24000 -c 1 x.aiff x.wav
        """

    private(set) var command = ""
    private var values: [String: String] = [:]
    private var flags: Set<String> = []

    init(_ words: [String]) {
        var rest = words[...]
        if let first = rest.first, !first.hasPrefix("--") {
            command = first
            rest = rest.dropFirst()
        }
        while let word = rest.first {
            rest = rest.dropFirst()
            guard word.hasPrefix("--") else { continue }
            var name = String(word.dropFirst(2))
            if name == "help" { command = "help" }
            if let equals = name.firstIndex(of: "=") {  // --name=value
                values[String(name[..<equals])] = String(name[name.index(after: equals)...])
                continue
            }
            name = name.trimmingCharacters(in: .whitespaces)
            if let value = rest.first, !value.hasPrefix("--") {
                values[name] = value
                rest = rest.dropFirst()
            } else {
                flags.insert(name)
            }
        }
    }

    func value(_ name: String) -> String? { values[name] }
    func number(_ name: String) -> Double? { values[name].flatMap(Double.init) }
    func flag(_ name: String) -> Bool { flags.contains(name) }

    /// The sign-in and Region: the flags, else the shell's AWS_REGION, else us-east-1.
    /// With no `--profile` the default chain is used (which honours AWS_PROFILE).
    var settings: AWSSettings {
        let environment = ProcessInfo.processInfo.environment
        let region = value("region") ?? environment["AWS_REGION"] ?? environment["AWS_DEFAULT_REGION"] ?? "us-east-1"
        return AWSSettings(profile: value("profile"), region: region.isEmpty ? "us-east-1" : region)
    }
}

func fail(_ message: String) -> Int32 {
    FileHandle.standardError.write(Data("sonic-probe: \(message)\n".utf8))
    return 1
}
