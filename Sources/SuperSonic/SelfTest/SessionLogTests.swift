// Checks of the session log: what a log looks like (as text), and what is
// really written to disk, through the app's own wiring, in a folder of its
// own under the system's temporary folder that is removed afterwards. The
// user's log folder is never touched.
import AppKit
import Foundation
import SuperSonicTypes

extension SelfTest {
    static func sessionLogFormat(_ t: inout TestLog) {
        t.group("session log, as text")
        let utc = TimeZone(identifier: "UTC")!
        // 15 December 2026, 09:41:07 UTC.
        let started = Date(timeIntervalSince1970: 1_797_327_667)
        t.equal(SessionLogFormat.fileName(started: started, timeZone: utc), "2026-12-15_09-41-07.log", "a log is named by when its session started")
        t.equal(SessionLogFormat.fileName(started: started, timeZone: utc, attempt: 2), "2026-12-15_09-41-07-2.log", "a second session in the same second gets its own name")
        t.check(SessionLogFormat.isLogFile("2026-12-15_09-41-07.log") && SessionLogFormat.isLogFile("2026-12-15_09-41-07-2.log"), "its own names are recognised")
        for other in ["notes.txt", "2026-12-15.log", ".DS_Store", "2026-12-15_09-41-07.log.bak", "x2026-12-15_09-41-07.log"] {
            t.check(!SessionLogFormat.isLogFile(other), "\(other) is not taken for a log")
        }

        // Rotation: the newest thirty stay.
        let days = (1...28).map { String(format: "2026-11-%02d_10-00-00.log", $0) } + (1...7).map { String(format: "2026-12-%02d_10-00-00.log", $0) }
        let stale = SessionLogFormat.stale(among: days.shuffled() + ["notes.txt", "old.log"])
        t.equal(Set(stale), Set(days.prefix(5)), "with 35 logs, the 5 oldest are the ones to go")
        t.check(!stale.contains("notes.txt") && !stale.contains("old.log"), "nothing that is not one of its logs is ever removed")
        t.equal(SessionLogFormat.stale(among: Array(days.prefix(30))), [], "thirty logs: nothing goes")
        t.equal(SessionLogFormat.stale(among: ["2026-12-15_09-41-07.log", "2026-12-15_09-41-07-2.log", "2026-12-15_09-41-06.log"], keep: 2), ["2026-12-15_09-41-06.log"], "of two logs from the same second, the second one is the newer")
        t.equal(SessionLogFormat.keep, 30, "thirty are kept")

        // One line per thing.
        t.equal(SessionLogFormat.line(at: 3.1204, "you", "What is\non my   screen?\n"), "    3.120  you       What is on my   screen?\n", "a line is the time, the kind and the words, and never breaks in two")
        t.equal(SessionLogFormat.line(at: 123.4, "result", "x"), "  123.400  result    x\n", "times line up")
        t.check(SessionLogFormat.line(at: -0.2, "phase", "off").hasPrefix("    0.000  "), "a time before the start is written as zero")

        // Cutting.
        t.equal(SessionLogFormat.cut("short", to: 10), "short", "a short text is left alone")
        t.equal(SessionLogFormat.cut(String(repeating: "a", count: 25), to: 10), String(repeating: "a", count: 10) + " … (cut: 15 more characters)", "a long one is cut, and says how much is missing")
        let big = String(repeating: "x", count: 5000)
        let result = SessionLogFormat.entry(for: TraceLine(kind: "result", name: "see", text: big, seconds: 0.0812))
        t.equal(result.kind, "result", "a tool's result is a result line")
        t.check(result.text.hasPrefix("see took 0.08 s: xxx"), "with the tool's name and how long it took")
        t.check(result.text.hasSuffix("(cut: \(5000 - SessionLogFormat.resultLimit) more characters)"), "and a long result cut to \(SessionLogFormat.resultLimit) characters")
        let call = SessionLogFormat.entry(for: TraceLine(kind: "tool", name: "click", text: #"{"target":"Send button"}"#))
        t.check(call == ("tool", #"click {"target":"Send button"}"#), "a tool call is written with its arguments")
        t.check(SessionLogFormat.entry(for: TraceLine(kind: "tool", name: "type", text: big)).text.count < SessionLogFormat.argumentLimit + 60, "long arguments are cut too")
        t.check(SessionLogFormat.entry(for: TraceLine(kind: "heard", text: "open mail")) == ("you", "open mail"), "what the user said is a 'you' line")
        t.check(SessionLogFormat.entry(for: TraceLine(kind: "said", text: big)) == ("said", big), "what the agent said is written whole")
        t.equal(SessionLogFormat.entry(for: TraceLine(kind: "interrupted", text: "")).kind, "interrupt", "talking over it is noted")
        t.equal(SessionLogFormat.entry(for: TraceLine(kind: "halted", text: "")).kind, "halted", "a halt is noted")

        // What changes in the status are written.
        func changes(_ old: AgentStatus, _ new: AgentStatus) -> [String] {
            SessionLogFormat.changes(from: old, to: new).map { "\($0.kind): \($0.text)" }
        }
        let listening = AgentStatus(phase: .listening)
        t.equal(changes(AgentStatus(), listening), ["phase: listening"], "a change of phase")
        t.equal(changes(listening, AgentStatus(phase: .listening, micLevel: 0.7, speakerLevel: 0.2)), [], "levels are never written")
        t.equal(changes(listening, AgentStatus(phase: .listening, heard: "a", saying: "b")), [], "words come from the agent's own account, not from the status")
        t.equal(changes(listening, AgentStatus(phase: .acting, doing: "Clicking Send", target: CGRect(x: -110, y: -408, width: 48, height: 48))), ["phase: acting", "doing: Clicking Send at -110,-408 48x48"], "what it is doing, and where on screen")
        t.equal(changes(listening, AgentStatus(phase: .listening, notice: "Reconnecting")), ["notice: Reconnecting"], "a notice")
        let failure = String(repeating: "No AWS sign-in was found. ", count: 40)
        t.equal(changes(listening, AgentStatus(phase: .error, error: failure)), ["phase: error", "error: " + failure], "a failure, whole, however long")
        t.equal(changes(listening, AgentStatus(phase: .listening, muted: true)), ["mute: on: the microphone is muted"], "mute on")
        t.equal(changes(AgentStatus(phase: .listening, muted: true), listening), ["mute: off: the microphone is live"], "mute off")

        // The heading says which models, and has no place for the AWS profile.
        let heading = SessionLogFormat.header(
            SessionLogFormat.Header(started: started, version: "0.1.0", region: "eu-north-1", voiceModel: "voice-model-id", voice: "amy", visionModel: "vision-model-id"),
            timeZone: utc)
        for wanted in ["Started:       2026-12-15 09:41:07 +0000", "Region:        eu-north-1", "Voice model:   voice-model-id", "Voice:         amy", "Vision model:  vision-model-id", "never sound, never pictures"] {
            t.check(heading.contains(wanted), "the heading has \"\(wanted)\"")
        }
        t.check(!heading.lowercased().contains("profile"), "the heading says nothing about an AWS profile")
        let ending = SessionLogFormat.footer(started: started, ended: started.addingTimeInterval(33.25), reason: "Stop was pressed", summary: "Turns: 1", timeZone: utc)
        t.check(ending.contains("Turns: 1") && ending.contains("Ended:         2026-12-15 09:41:40 +0000 after 33.2 s (Stop was pressed)"), "the ending has the agent's summary, the time, the length and why it ended")
    }

    static func sessionLogOnDisk(_ t: inout TestLog) {
        t.group("session log, on disk")
        NSApplication.shared.setActivationPolicy(.prohibited)  // windows are made (never shown) below
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("supersonic-selftest-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        defer { try? files.removeItem(at: folder.deletingLastPathComponent()) }

        // The app, wired as it really is, around an agent that does what the test tells it.
        var made: [RecordingAgent] = []
        var reportsMade: [SessionReports] = []
        let store = MemoryStore(["aws.profile": "a-secret-profile-name", "aws.region": "eu-north-1", "voice": "amy"])
        var environment = AppEnvironment(
            store: store, permissions: FixedPermissions(), signIn: FixedSignIn(), escape: KeyMonitorEscapeWatcher(),
            makeAgent: { _, reports in
                let agent = RecordingAgent()
                made.append(agent)
                reportsMade.append(reports)
                reports.summary.provide { "Turns: 1\n  1. typed: open mail" }
                return agent
            },
            standIn: false, opensOnboarding: false)
        environment.registersHotkeys = false
        environment.showsInterface = false
        environment.logFolder = folder
        let controller = AppController(environment: environment)
        /// The logs in the folder, oldest first.
        func logs() -> [String] { Array(SessionLogFormat.newestFirst((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).reversed()) }
        func text(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        func mode(_ url: URL) -> Int { ((try? files.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1 }
        func menuOffersLogs() -> Bool { MenuModel.entries(controller.menuState()).contains { $0.kind == .action(.logs) } }

        // Off, which is how it starts: nothing is written and the folder is not even made.
        t.check(!controller.settings.sessionLogIsOn && !controller.settings.keepsSessionLog, "the log is off unless it is switched on")
        t.check(!menuOffersLogs(), "off, and no folder: the menu does not offer the logs")
        controller.start()
        made[0].report(AgentStatus(phase: .listening))
        reportsMade[0].trace?(TraceLine(kind: "said", text: "should not be anywhere"))
        t.check(reportsMade[0].trace == nil, "off: the agent is not even asked for its account")
        controller.driver.stop()
        t.check(!files.fileExists(atPath: folder.path), "off: the folder is not created")
        t.check(!files.fileExists(atPath: folder.deletingLastPathComponent().path), "nor anything above it")

        // Switched on the way `defaults write` does it, behind the app's back: the next Start keeps a log.
        store.set(true, for: "log.sessions")
        t.check(controller.settings.sessionLogIsOn, "the stored switch is what counts")
        t.check(menuOffersLogs(), "on: the menu offers the logs")
        // Thirty-five older logs and two files that are not logs are already there.
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = (1...35).map { String(format: "2020-01-%02d_10-00-00.log", $0) }
        for name in old + ["notes.txt", "keep-me.log"] { files.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data("old".utf8)) }
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        controller.start()
        let current = logs().last ?? ""
        t.check(!old.contains(current) && !current.isEmpty, "Start makes a new log file")
        t.equal(logs().count, 30, "and only the newest thirty logs are left")
        t.equal(Set(logs()).intersection(old).count, 29, "the new one and the 29 newest of the old")
        t.check(!files.fileExists(atPath: folder.appendingPathComponent(old[0]).path) && !files.fileExists(atPath: folder.appendingPathComponent(old[5]).path), "the oldest are gone")
        t.check(files.fileExists(atPath: folder.appendingPathComponent("notes.txt").path) && files.fileExists(atPath: folder.appendingPathComponent("keep-me.log").path), "files that are not its logs are left alone")
        t.equal(mode(folder), 0o700, "the folder is private to the user (0700), even if it was not before")
        t.equal(mode(folder.appendingPathComponent(current)), 0o600, "the file is private to the user (0600)")

        // The heading is there before anything else happens.
        let heading = text(current)
        t.check(heading.contains("Region:        eu-north-1") && heading.contains("Voice:         amy"), "the settings in use are at the top")
        t.check(heading.contains("Voice model:   \(ModuleFacts.voiceModel)") && heading.contains("Vision model:  \(ModuleFacts.defaultVisionModel) (automatic)"), "with the models")

        // A session, as the agent would report it. Each thing is in the file the moment it has happened.
        let agent = made[1]
        let trace = reportsMade[1].trace
        t.check(trace != nil, "on: the agent is asked for its account")
        agent.report(AgentStatus(phase: .listening))
        t.check(text(current).contains("phase     listening\n"), "a phase is in the file as soon as it happens, not when the session ends")
        controller.send("open mail")
        wait { agent.calls.contains("send open mail") }
        trace?(TraceLine(kind: "heard", text: "open mail"))
        trace?(TraceLine(kind: "tool", name: "open", text: #"{"name":"Mail"}"#))
        agent.report(AgentStatus(phase: .acting, heard: "open mail", doing: "Opening Mail", target: CGRect(x: 10, y: 20, width: 30, height: 40)))
        trace?(TraceLine(kind: "result", name: "open", text: String(repeating: "r", count: 4000), seconds: 1.234))
        trace?(TraceLine(kind: "said", text: "Mail is open."))
        agent.report(AgentStatus(phase: .speaking, heard: "open mail", saying: "Mail is open.", micLevel: 0.9, speakerLevel: 0.8))
        trace?(TraceLine(kind: "heard", text: "what is on my screen"))
        agent.report(AgentStatus(phase: .listening, notice: "The network dropped. Reconnecting."))
        controller.driver.toggleMute()
        controller.driver.halt()
        var soFar = text(current)
        for wanted in [
            "typed     open mail\n", #"tool      open {"name":"Mail"}"#, "doing     Opening Mail at 10,20 30x40\n", "result    open took 1.23 s: rrr",
            "(cut: \(4000 - SessionLogFormat.resultLimit) more characters)\n", "said      Mail is open.\n", "you       what is on my screen\n",
            "phase     speaking\n", "notice    The network dropped. Reconnecting.\n", "mute      on: the microphone is muted\n", "halt      asked",
        ] {
            t.check(soFar.contains(wanted), "the log has \"\(wanted.trimmingCharacters(in: .newlines))\"")
        }
        t.equal(soFar.components(separatedBy: "open mail").count - 1, 1, "a typed request is written once, not again as something heard")
        t.check(!soFar.contains("a-secret-profile-name"), "the AWS profile's name is nowhere in the log")
        t.check(!soFar.lowercased().contains("level"), "levels are not in the log")
        t.check(!soFar.contains("Ended:"), "the session is still on: no ending yet")

        // It fails: the failure is written whole, then the agent's summary and the ending.
        let failure = "The voice session ended: " + String(repeating: "the service closed the stream. ", count: 30)
        agent.report(AgentStatus(phase: .error, error: failure))
        soFar = text(current)
        t.check(soFar.contains("error     " + failure.trimmingCharacters(in: .whitespaces) + "\n"), "a failure is written whole")
        t.check(soFar.contains("Turns: 1\n  1. typed: open mail\n"), "the agent's own summary of the turns is at the end")
        t.check(soFar.contains("Ended:") && soFar.hasSuffix("(the session ended with a failure)\n"), "and the last line says when and why it ended")
        // Nothing is added after the end.
        trace?(TraceLine(kind: "said", text: "a late word"))
        t.equal(text(current), soFar, "nothing is written to a log after its session has ended")

        // The next session gets its own file; Stop ends it.
        controller.toggle()
        t.equal(logs().count, 30, "a new session, a new file, and still thirty")
        let next = logs().last ?? ""
        t.check(next != current, "the new session has its own file")
        controller.driver.stop()
        t.check(text(next).hasSuffix("(Stop was pressed)\n") && text(next).contains("phase     off\n"), "Stop is in the log, and ends it")

        // Switched off again: no new file.
        store.set(false, for: "log.sessions")
        controller.start()
        made.last?.report(AgentStatus(phase: .listening))
        controller.driver.stop()
        t.equal(logs().last, next, "off again: the next session writes nothing")
        t.check(menuOffersLogs(), "the menu still offers the logs that are there")

        // Two sessions started within the same second do not share a file.
        let header = SessionLogFormat.Header(started: Date(timeIntervalSince1970: 1_797_327_667), version: "t", region: "r", voiceModel: "v", voice: "v", visionModel: "v")
        let first = SessionLog.start(in: folder, header: header)
        let second = SessionLog.start(in: folder, header: header)
        t.check(first != nil && second != nil && first?.url != second?.url, "two sessions in one second get two files")
        t.check(second?.url.lastPathComponent.hasSuffix("-2.log") == true, "the second is marked as the second")
        first?.close(reason: "test", summary: "")
        second?.close(reason: "test", summary: "")
        t.check(first?.isOpen == false, "a closed log is closed")

        // A folder that cannot be made: no log, and the session still runs.
        let blocked = folder.appendingPathComponent("notes.txt").appendingPathComponent("Logs")
        t.check(SessionLog.start(in: blocked, header: header) == nil, "where the folder cannot be made there is no log, and no crash")
    }

    static func silentAudio(_ t: inout TestLog) {
        t.group("a real run without sound")
        let audio = SilentAudio()
        t.check(!audio.isPlaying, "nothing queued, nothing playing")
        audio.play(Data(count: 9600))  // a fifth of a second of 24 kHz 16-bit sound
        t.check(audio.isPlaying, "queued voice counts as playing")
        wait(0.35) { !audio.isPlaying }
        t.check(!audio.isPlaying, "and stops when it would have been heard out")
        audio.play(Data(count: 480_000))
        audio.flush()
        t.check(!audio.isPlaying, "flushing empties it at once")
    }
}
