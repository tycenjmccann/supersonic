// --trial: runs a table of requests against the live voice model and counts
// how often the right tool calls came back. Everything is the shipped code
// (the session, the dispatcher, the prompt, the tools) except what would
// touch this Mac: the Mac is a pretend one (TrialMac), the vision model and
// the video parts are stand-ins, speech comes from files made with `say -o`
// (which writes a file and plays nothing), and the reply is never played.
import Foundation
import SonicKit
import SuperSonicCore
import SuperSonicTypes

struct TrialSettings {
    var table = "base"
    /// Give the agent the video tools (the video tables always do).
    var video = false
    var runs = 3
    var parallel = 4
    var only: Set<String> = []
    /// Where the spoken requests are kept as WAV files, so a second run does not make them again.
    var clips: String?
    /// How long the pretend video model takes over a video.
    var jobSeconds = 5.0
    var json: String?
    var verbose = false
    var aws = AWSSettings()
    var voice = NovaSonicSession.defaultVoice
    var system: String?
    var videoSystem: String?
}

/// One turn of one run, judged.
struct TrialRow {
    let key: String
    let turn: Int
    let run: Int
    var ok = false
    var parts: [String: Bool] = [:]
    var heard = ""
    var said = ""
    var calls: [TrialCall] = []
    var lines: [String] = []
    /// Set when the session itself failed, which is no fault of the prompt.
    var failed: String?
}

/// What a session reported, kept in order from whichever task reports it.
final class TrialLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [TrialEvent] = []
    private var noteCount = 0

    var count: Int { lock.withLock { all.count } }
    /// How many notes have gone to the model.
    var notes: Int { lock.withLock { noteCount } }
    func events(from mark: Int) -> [TrialEvent] { lock.withLock { Array(all.dropFirst(mark)) } }

    func add(_ trace: AgentTrace) {
        lock.withLock {
            switch trace {
            case .heard(let text): all.append(.heard(text))
            case .said(let text): all.append(.said(text))
            case .toolCall(let made):
                // A list of one is the same request as a single target: the dispatcher treats them alike.
                var arguments = made.arguments
                if made.name == "click", let targets = arguments["targets"]?.array, targets.count == 1, arguments["target"]?.string == nil,
                    case .object(var fields) = arguments
                {
                    fields["target"] = targets[0]
                    fields["targets"] = nil
                    arguments = .object(fields)
                }
                all.append(.call(TrialCall(name: made.name, arguments: arguments)))
            case .toolResult(let made, let result, _): all.append(.result(made.name, result))
            case .note(let text):
                noteCount += 1
                all.append(.note(text))
            case .interrupted, .halted, .info: break
            }
        }
    }

    static func line(_ event: TrialEvent) -> String {
        switch event {
        case .heard(let text): return "heard: \(text)"
        case .said(let text): return "said:  \(text)"
        case .call(let made): return "tool:  \(made.name) \(made.arguments.json)"
        case .result(_, let result): return "       -> \(result.json)"
        case .note(let text): return "note:  \(text)"
        }
    }
}

enum TrialClips {
    /// Speech for each spoken request, written to WAV files. No sound is played.
    static func make(_ texts: [String], in folder: URL) throws -> [String: Data] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [String: Data] = [:]
        for text in Set(texts) {
            let name = text.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined().prefix(70)
            let wav = folder.appendingPathComponent(name + ".wav")
            if !FileManager.default.fileExists(atPath: wav.path) {
                let aiff = folder.appendingPathComponent(name + ".aiff")
                try run("/usr/bin/say", ["-o", aiff.path, text])
                try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@24000", "-c", "1", aiff.path, wav.path])
                try? FileManager.default.removeItem(at: aiff)
            }
            out[text] = try Wav.read(wav.path)
        }
        return out
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw Wav.Unreadable(description: "\(tool) failed making a spoken request.") }
    }
}

enum TrialRunner {
    static func run(_ settings: TrialSettings) async -> Int32 {
        var settings = settings
        let table: [Trial]
        switch settings.table {
        case "base": table = TrialTables.base
        case "windows": table = TrialTables.windows
        case "typing": table = TrialTables.typing
        case "video": (table, settings.video) = (TrialTables.video, true)
        case "chain": (table, settings.video) = (TrialTables.chain, true)
        default:
            print("There is no table called \(settings.table). The tables are base, windows, typing, video and chain.")
            return 2
        }
        let chosen = table.filter { settings.only.isEmpty || settings.only.contains($0.key) }
        guard !chosen.isEmpty else {
            print("No conversation in the table has that key.")
            return 2
        }
        let folder = settings.clips.map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-trial-clips")
        let clips: [String: Data]
        do {
            clips = try TrialClips.make(chosen.flatMap(\.turns).filter { $0.how == .spoken }.map(\.text), in: folder)
        } catch {
            print(error)
            return 2
        }
        let turns = chosen.map(\.turns.count).reduce(0, +)
        print("trial: \(settings.table), \(chosen.count) conversations, \(turns) requests, \(settings.runs) runs each, video tools \(settings.video ? "on" : "off"). The Mac is a pretend one; no sound is played.")

        let started = Date()
        let jobs = chosen.flatMap { trial in (0..<settings.runs).map { (trial, $0) } }
        var rows: [TrialRow] = []
        let fixed = settings
        await withTaskGroup(of: [TrialRow].self) { group in
            var running = 0
            for (trial, run) in jobs {
                if running >= fixed.parallel, let done = await group.next() {
                    rows += done
                    running -= 1
                }
                group.addTask {
                    var result = await one(trial, run: run, fixed, clips)
                    // A session that never ran is tried once more; a wrong tool call is not.
                    if result.contains(where: { $0.failed != nil }) { result = await one(trial, run: run, fixed, clips) }
                    return result
                }
                running += 1
            }
            for await done in group { rows += done }
        }

        report(chosen, rows, settings, seconds: Date().timeIntervalSince(started))
        if let path = settings.json {
            let all = rows.map { row -> JSONValue in
                [
                    "key": .string(row.key), "turn": .number(Double(row.turn)), "run": .number(Double(row.run)), "ok": .bool(row.ok),
                    "parts": .object(row.parts.mapValues { .bool($0) }), "heard": .string(row.heard), "said": .string(row.said),
                    "lines": .array(row.lines.map { .string($0) }), "failed": row.failed.map { .string($0) } ?? .null,
                ]
            }
            try? JSONValue.array(all).json.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return 0
    }

    /// One conversation, once.
    static func one(_ trial: Trial, run: Int, _ settings: TrialSettings, _ clips: [String: Data]) async -> [TrialRow] {
        let mac = TrialMac(trial.screen)
        let world = settings.video ? TrialVideo(mac: mac, jobSeconds: settings.jobSeconds, front: trial.front) : nil
        defer { world?.cleanUp() }
        let audio = FileAudio(replyPath: nil)
        let voice = NovaSonicSession(settings: settings.aws, voice: settings.voice, model: NovaSonicSession.defaultModel)
        var options = AgentOptions()
        if let system = settings.system { options.system = system }
        if let section = settings.videoSystem { options.videoSystem = section }
        let session = AgentSession(voice: voice, audio: audio, mac: mac, sight: TrialSight(), video: world?.parts, options: options)
        let log = TrialLog()
        session.onTrace = { log.add($0) }

        var rows = trial.turns.indices.map { TrialRow(key: trial.key, turn: $0, run: run) }
        await session.start()
        guard session.status.phase != .error, session.status.phase != .off else {
            let why = session.status.error ?? "The session did not start."
            for index in rows.indices { rows[index].failed = why }
            return rows
        }
        try? await Task.sleep(for: .milliseconds(500))

        var notesSent = 0
        for (index, turn) in trial.turns.enumerated() {
            let mark = log.count
            let landMark = mac.landings.count
            if let screen = turn.hands {
                mac.userBrings(screen)
                session.userActivity()
                // Their hands come off the mouse before they speak.
                try? await Task.sleep(for: .milliseconds(900))
            }
            switch turn.how {
            case .spoken: audio.speak(clips[turn.text] ?? Data())
            case .typed: await session.send(text: turn.text)
            case .note:
                notesSent += 1
                session.note(turn.text)
            }
            await wait(for: turn, session, audio, log, world, notesSent: notesSent, mark: mark)
            let events = log.events(from: mark)
            let outcome = TurnOutcome(events: events, video: world, landed: Array(mac.landings.dropFirst(landMark)), texts: mac.texts)
            rows[index].ok = turn.want.check(outcome)
            for part in turn.want.parts { rows[index].parts[part.name] = part.holds(outcome) }
            rows[index].calls = outcome.calls
            rows[index].said = outcome.said
            rows[index].heard = events.compactMap { event -> String? in
                if case .heard(let text) = event { return text }
                return nil
            }.joined(separator: " ")
            rows[index].lines = events.map(TrialLog.line)
            let phase = session.status.phase
            if phase == .error || phase == .off {
                // The stream went away: what was not reached, and a turn with nothing in it, is no verdict on the prompt.
                let why = session.status.error ?? "The session ended early."
                for later in rows.indices where later > index || (later == index && events.isEmpty) { rows[later].failed = why }
                break
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        await session.stop()
        if settings.verbose {
            let lines = rows.flatMap { row in ["  [\(trial.key) run \(run + 1) turn \(row.turn + 1): \(row.ok ? "hit" : "MISS")]"] + row.lines.map { "    " + $0 } }
            print(lines.joined(separator: "\n"))
        }
        return rows
    }

    /// A turn is over when the agent has been listening, with nothing owed, for a moment.
    private static func wait(
        for turn: TrialTurn, _ session: AgentSession, _ audio: FileAudio, _ log: TrialLog, _ world: TrialVideo?, notesSent: Int, mark: Int
    ) async {
        let deadline = Date().addingTimeInterval(turn.limit)
        while audio.isSpeaking, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        // It has to begin: a spoken request is heard only after its clip, and a note goes in only into silence.
        let beginBy = Date().addingTimeInterval(turn.how == .spoken ? 8 : 6)
        while log.count == mark, Date() < min(beginBy, deadline) { try? await Task.sleep(for: .milliseconds(20)) }
        var quietSince: Date?
        while Date() < deadline {
            let phase = session.status.phase
            if phase == .error || phase == .off { return }
            // A background job still running, or its note not yet with the model: the turn is not over.
            let owed = (world?.jobsStarted ?? 0) + notesSent - log.notes
            if phase == .listening, owed <= 0, world?.busy != true {
                let since = quietSince ?? Date()
                quietSince = since
                if Date().timeIntervalSince(since) > turn.settle { return }
            } else {
                quietSince = nil
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func report(_ trials: [Trial], _ rows: [TrialRow], _ settings: TrialSettings, seconds: Double) {
        print(String(format: "\n==== %@: %d runs each, video tools %@, %.0f s ====", settings.table, settings.runs, settings.video ? "on" : "off", seconds))
        var hits = 0, total = 0, broken = 0
        for trial in trials {
            for (index, turn) in trial.turns.enumerated() {
                let mine = rows.filter { $0.key == trial.key && $0.turn == index }
                let judged = mine.filter { $0.failed == nil }
                let good = judged.filter(\.ok).count
                hits += good
                total += judged.count
                broken += mine.count - judged.count
                let said = judged.map { String($0.said.prefix(70)) }.joined(separator: " | ")
                print("\(good)/\(judged.count)  \(trial.key.padding(toLength: 22, withPad: " ", startingAt: 0)) [\(turn.how.rawValue.prefix(1))] \"\(turn.text.prefix(64))\"  want: \(turn.want.label.prefix(90))")
                print("       said: \(said)")
                for part in turn.want.parts {
                    print("       \(judged.filter { $0.parts[part.name] == true }.count)/\(judged.count)  \(part.name)")
                }
                for row in judged where !row.ok {
                    let calls = row.calls.map { "\($0.name) \($0.arguments.json)" }.joined(separator: "; ")
                    print("       MISS run \(row.run + 1): heard=\"\(row.heard)\" calls=[\(calls)] said=\"\(row.said.prefix(200))\"")
                }
                for row in mine where row.failed != nil { print("       NOT RUN run \(row.run + 1): \(row.failed ?? "")") }
            }
        }
        print("\nTOTAL \(hits)/\(total)" + (broken > 0 ? "  (\(broken) requests not run: the session failed)" : ""))
    }
}
