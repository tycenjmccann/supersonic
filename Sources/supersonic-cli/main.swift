// supersonic-cli: a whole SuperSonic session without the app. Speech comes
// from WAV files or typed text, the reply goes to a WAV file, and a
// timeline and the per-turn timings are printed. For tests, demos of the
// tool choice, and measuring where the time goes.
import Foundation
import MacControl
import SonicKit
import SonicVideo
import SuperSonicCore
import SuperSonicTypes

let usage = """
    supersonic-cli: run a SuperSonic session from the command line. No sound is made.

      --text "..."      a request, typed (may be given several times; turns run in order)
      --wav <file>      a request, spoken: a 16-bit WAV, fed at the pace of speech
      --over <file>     a spoken request said over the reply to the turn before it (one second in)
      --pause <secs>    wait between turns
      --dry             read the Mac but do nothing to it; print what would be done
      --fake            no AWS and no Mac: a scripted stand-in, to check this tool
      --out <file>      where the reply audio goes (default: none is written)
      --wait <secs>     the longest to wait for one turn (default 40)
      --region <name>   AWS Region (default: AWS_REGION, else us-east-1)
      --profile <name>  AWS profile (default: the usual chain)
      --voice <name>    Nova Sonic voice (default \(NovaSonicSession.defaultVoice))
      --vision <model>  the model behind look (default \(BedrockVision.defaultModel))
      --system <file>   a text file to use as the system prompt, to try a wording
      --print-spec      print the system prompt and tools as JSON, and exit (with --video: as an agent with the video tools gets them)
      --results         print every tool result in full

    Trying the prompt and the tools against the live model, on a pretend Mac (nothing on this Mac is read or touched):
      --trial <table>   run a table of requests and count the right tool calls: base (the 39 the prompt was tuned on), windows, typing, video, chain
      --video           give the agent the video tools (the video and chain tables always do)
      --runs <n>        how many times each conversation is run (default 3)
      --parallel <n>    how many conversations run at once (default 4)
      --only <keys>     only these conversations, by key, separated by commas
      --clips <folder>  where the spoken requests are kept as WAV files (default: a temporary folder)
      --video-system <file>  a text file to use as the prompt's video section, to try a wording
      --job-seconds <n> how long the pretend video model takes over a video (default 5)
      --json <file>     write every turn of every run to a file
      --verbose         print each conversation as it ends

    Make a spoken request:  say -o r.aiff "open TextEdit" && afconvert -f WAVE -d LEI16@24000 -c 1 r.aiff r.wav
    """

enum Turn {
    case text(String)
    case wav(String)
    /// Spoken while the agent is still answering the turn before: talking over it.
    case over(String)
    case pause(Double)
}

struct Arguments {
    var turns: [Turn] = []
    var dry = false
    var fake = false
    var out: String?
    var wait = 40.0
    var region = ProcessInfo.processInfo.environment["AWS_REGION"] ?? "us-east-1"
    var profile: String?
    var voice = NovaSonicSession.defaultVoice
    var vision = BedrockVision.defaultModel
    var printSpec = false
    var results = false
    var system: String?
    var videoSystem: String?
    var trial = TrialSettings()
    var isTrial = false

    init(_ raw: [String]) throws {
        var rest = raw[...]
        func value(_ flag: String) throws -> String {
            guard let next = rest.first else { throw Wav.Unreadable(description: "\(flag) needs a value.") }
            rest = rest.dropFirst()
            return next
        }
        while let flag = rest.first {
            rest = rest.dropFirst()
            switch flag {
            case "--text": turns.append(.text(try value(flag)))
            case "--wav": turns.append(.wav(try value(flag)))
            case "--over": turns.append(.over(try value(flag)))
            case "--pause": turns.append(.pause(Double(try value(flag)) ?? 1))
            case "--dry": dry = true
            case "--fake": fake = true
            case "--out": out = try value(flag)
            case "--wait": wait = Double(try value(flag)) ?? wait
            case "--region": region = try value(flag)
            case "--profile": profile = try value(flag)
            case "--voice": voice = try value(flag)
            case "--vision": vision = try value(flag)
            case "--system": system = try value(flag)
            case "--print-spec": printSpec = true
            case "--results": results = true
            case "--trial":
                trial.table = try value(flag)
                isTrial = true
            case "--video": trial.video = true
            case "--runs": trial.runs = max(1, Int(try value(flag)) ?? 3)
            case "--parallel": trial.parallel = max(1, Int(try value(flag)) ?? 4)
            case "--only": trial.only = Set(try value(flag).split(separator: ",").map(String.init))
            case "--clips": trial.clips = try value(flag)
            case "--video-system": videoSystem = try value(flag)
            case "--job-seconds": trial.jobSeconds = Double(try value(flag)) ?? 5
            case "--json": trial.json = try value(flag)
            case "--verbose": trial.verbose = true
            case "-h", "--help": throw Wav.Unreadable(description: usage)
            default: throw Wav.Unreadable(description: "Unknown option \(flag).\n\n\(usage)")
            }
        }
    }
}

/// Lines with the time since the start, printed in order from any task.
final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private let started = Date()
    private var lastPhase = AgentPhase.off
    private var lastDoing = ""
    private var clipEnd: Date?

    /// The spoken clip has just been said to its end: the next thing heard is timed from here.
    func clipEnded() { lock.withLock { clipEnd = Date() } }

    /// Seconds from the end of the clip to now, once per clip. This is the
    /// service's own wait for the end of speech plus its transcription; the
    /// timings table starts counting after it.
    func sinceClip() -> String {
        lock.withLock {
            guard let end = clipEnd else { return "" }
            clipEnd = nil
            return String(format: "  (%.2f s after the clip ended)", Date().timeIntervalSince(end))
        }
    }

    func say(_ text: String) {
        lock.withLock { print(String(format: "[%7.3f] %@", Date().timeIntervalSince(started), text)) }
    }

    func status(_ status: AgentStatus) {
        let changed = lock.withLock { () -> Bool in
            let changed = status.phase != lastPhase || status.doing != lastDoing
            lastPhase = status.phase
            lastDoing = status.doing
            return changed
        }
        guard changed else { return }
        var line = "· \(status.phase.rawValue)"
        if !status.doing.isEmpty { line += ": \(status.doing)" }
        if let target = status.target { line += String(format: " at %.0f,%.0f %.0fx%.0f", target.minX, target.minY, target.width, target.height) }
        if let error = status.error { line += " ERROR \(error)" }
        say(line)
    }
}

func run(_ arguments: Arguments) async -> Int32 {
    if arguments.printSpec {
        let spec = AgentOptions().spec(video: arguments.trial.video)
        let tools = spec.tools.map { JSONValue.object(["name": .string($0.name), "description": .string($0.description), "schema": $0.schema]) }
        print(JSONValue.object(["system": .string(spec.system), "tools": .array(tools)]).json)
        return 0
    }
    if arguments.isTrial {
        // A trial never makes a MacController: its Mac is a pretend one.
        var settings = arguments.trial
        settings.aws = AWSSettings(profile: arguments.profile, region: arguments.region)
        settings.voice = arguments.voice
        for (path, keep) in [(arguments.system, \TrialSettings.system), (arguments.videoSystem, \TrialSettings.videoSystem)] {
            guard let path else { continue }
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty else {
                print("Cannot read the prompt text in \(path).")
                return 2
            }
            settings[keyPath: keep] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return await TrialRunner.run(settings)
    }
    guard !arguments.turns.isEmpty else {
        print(usage)
        return 2
    }
    // Read every clip before the session opens: a missing file should not cost a connection.
    var clips: [String: Data] = [:]
    for turn in arguments.turns {
        let path: String
        switch turn {
        case .wav(let file), .over(let file): path = file
        default: continue
        }
        do { clips[path] = try Wav.read(path) } catch {
            print(error)
            return 2
        }
    }

    let timeline = Timeline()
    let audio = FileAudio(replyPath: arguments.out)
    let voice: VoiceSession
    let mac: MacControlling
    let sight: Sight
    var video: VideoParts?
    var drawing: DrawParts?
    if arguments.fake {
        voice = ScriptedVoice()
        mac = StillMac { timeline.say("  mac: " + $0) }
        sight = CannedSight()
    } else {
        let settings = AWSSettings(profile: arguments.profile, region: arguments.region)
        voice = NovaSonicSession(settings: settings, voice: arguments.voice, model: NovaSonicSession.defaultModel)
        sight = BedrockVision(settings: settings, model: arguments.vision)
        let real = MacController()
        mac = arguments.dry ? DryMac(real: real) { timeline.say("  dry: " + $0) } : real
        // A dry run does nothing to the Mac, so it records, cuts and draws nothing either.
        if !arguments.dry {
            drawing = DrawParts(artist: BedrockArtist(settings: settings), hand: real)
            let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
            video = VideoParts(
                recorder: ScreenRecorder(), watcher: BedrockVideo(settings: settings), editor: VideoEditor(), files: MacFileFinder(),
                folder: movies.appendingPathComponent("SuperSonic", isDirectory: true), player: QuickTimePlayer())
        }
        let allowed = real.permissions
        if !allowed.accessibility { timeline.say("! This program is not allowed to use Accessibility: it cannot read or operate the Mac.") }
        if !allowed.screenRecording { timeline.say("! This program is not allowed to record the screen: look will not work.") }
    }

    var options = AgentOptions()
    if let path = arguments.system {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty else {
            print("Cannot read the system prompt in \(path).")
            return 2
        }
        options.system = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let session = AgentSession(voice: voice, audio: audio, mac: mac, sight: sight, video: video, drawing: drawing, options: options)
    let showResults = arguments.results
    session.onStatus = { timeline.status($0) }
    session.onTrace = { event in
        switch event {
        case .heard(let text): timeline.say("heard: \(text)" + timeline.sinceClip())
        case .said(let text): timeline.say("said:  \(text)")
        case .toolCall(let call): timeline.say("tool:  \(call.name) \(call.arguments.json)")
        case .toolResult(_, let result, let seconds):
            let text = result.json
            timeline.say(String(format: "       -> %.2f s  %@", seconds, showResults || text.count <= 300 ? text : String(text.prefix(300)) + "..."))
        case .note(let text): timeline.say("note:  \(text)")
        case .interrupted: timeline.say("interrupted: the speaker was emptied")
        case .halted: timeline.say("halted")
        case .info(let text): timeline.say(text)
        }
    }

    await session.start()
    guard session.status.phase != .error, session.status.phase != .off else {
        timeline.say("could not start: \(session.status.error ?? "no reason given")")
        return 1
    }

    /// A turn is over when the agent has been back to listening for a moment.
    func waitForTurn(spoken: Bool) async {
        let deadline = Date().addingTimeInterval(arguments.wait)
        // First it has to start: a spoken request is heard only when its clip has been said.
        while audio.isSpeaking, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        if spoken { timeline.clipEnded() }
        let startBy = Date().addingTimeInterval(spoken ? 8 : 4)
        while session.status.phase == .listening, Date() < min(startBy, deadline) { try? await Task.sleep(for: .milliseconds(20)) }
        var listeningSince: Date?
        while Date() < deadline {
            let phase = session.status.phase
            if phase == .error || phase == .off { return }
            if phase == .listening {
                listeningSince = listeningSince ?? Date()
                if Date().timeIntervalSince(listeningSince!) > 1.2 { return }
            } else {
                listeningSince = nil
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        timeline.say("! gave up waiting for this turn after \(Int(arguments.wait)) s")
    }

    /// With a turn to be said over this one: wait only until the agent has been speaking for a second.
    func waitUntilSpeaking() async {
        let deadline = Date().addingTimeInterval(arguments.wait)
        while session.status.phase != .speaking, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        try? await Task.sleep(for: .seconds(1))
    }

    for (index, turn) in arguments.turns.enumerated() {
        if session.status.phase == .error || session.status.phase == .off { break }
        var talkedOver = false
        if index + 1 < arguments.turns.count, case .over = arguments.turns[index + 1] { talkedOver = true }
        switch turn {
        case .text(let text):
            timeline.say("typed: \(text)")
            await session.send(text: text)
            if talkedOver { await waitUntilSpeaking() } else { await waitForTurn(spoken: false) }
        case .wav(let path), .over(let path):
            let pcm = clips[path] ?? Data()
            timeline.say(String(format: "speaking %@ (%.1f s)", (path as NSString).lastPathComponent, Double(pcm.count) / 2 / Double(Wav.rate)))
            audio.speak(pcm)
            if talkedOver { await waitUntilSpeaking() } else { await waitForTurn(spoken: true) }
        case .pause(let seconds):
            try? await Task.sleep(for: .seconds(seconds))
        }
    }

    let failed = session.status.error
    let timings = session.timings
    let usage = session.usage
    await session.stop()

    print("\n" + TurnTiming.table(timings))
    print(String(format: "\nreply audio: %.1f s%@; speaker emptied %d times; tokens in %d, out %d", audio.replySeconds,
                 arguments.out.map { " written to \($0)" } ?? "", audio.flushCount, usage.input, usage.output))
    if let failed {
        print("ended with an error: \(failed)")
        return 1
    }
    return 0
}

do {
    let arguments = try Arguments(Array(CommandLine.arguments.dropFirst()))
    exit(await run(arguments))
} catch {
    print(error)
    exit(2)
}
