// What the command line asks for. Besides running as the app, the binary can
// draw its own interface to PNG files, check itself and do a short smoke
// run, all without opening a window that takes the keyboard.
import Foundation

enum LaunchMode: Equatable {
    /// The menu-bar app. `scripted` runs against the scripted stand-in agent instead of the real one.
    case app(scripted: Bool)
    /// Draw one named view (or `all`, or `list`) off screen.
    case shot(name: String, out: String?, scale: Double)
    case selfTest
    /// Start everything except onboarding, run the scripted agent for a few seconds, report and exit.
    /// `stuck` uses an agent that never finishes stopping, to prove Quit does not wait for it.
    case smoke(SmokeOptions)
    /// Have macOS ask now whether SuperSonic may control QuickTime Player (see QuickTimePlayer), then exit.
    case allowQuickTime
    case help
    case invalid(String)

    static let usage = """
        SuperSonic                       run the menu-bar app
        SuperSonic --scripted            run it against the scripted stand-in agent (no AWS, no audio)
        SuperSonic --shot <name> --out <file.png> [--scale 2]
                                         draw one view off screen; names: --shot list
        SuperSonic --shot all --out <folder>
                                         draw every view, light and dark
        SuperSonic --selftest            run the built-in checks; exit code 0 when all pass
        SuperSonic --allow-quicktime     have macOS ask now whether SuperSonic may control QuickTime Player
                                         (needed to open a video at a moment), wait for the answer, and exit
        SuperSonic --smoke [seconds] [--stuck] [--live] [--out <file.png>]
                                         short run with no onboarding and nothing stored, then exit;
                                         --stuck gives it an agent that never finishes stopping;
                                         --live reads the real settings and permissions (still the scripted agent);
                                         --out saves a picture of the live display's window
        SuperSonic --smoke [seconds] --real [--type "<request>"]... [--halt-after <seconds>] [--restart]
                   [--muted] [--expect "<text>"] [--out <prefix>]
                                         a REAL session (AWS, microphone, the Mac), from a shell that has the
                                         macOS permissions. MUTE THE SOUND OUTPUT FIRST: scripts/quiet-run.sh does.
                                         The AWS profile and Region come from AWS_PROFILE and AWS_REGION.
                                         With no --type it listens for [seconds] (default 15) and quits.
                                         --type sends a request the way the typing panel does (may be repeated);
                                         --halt-after stops it that many seconds into each request (the Esc twice path);
                                         --restart stops the first session and starts a second before going on;
                                         --muted starts with the microphone muted;
                                         --expect checks, through Accessibility, that the front window holds a text;
                                         --no-audio uses no microphone and no speakers (they are in use);
                                         --out saves pictures of the display in each phase as <prefix>-<phase>.png
        Any --smoke run also takes:
                   --hidden              stay out of sight: no menu-bar item, nothing put on screen
                   --log <folder>        keep a session log, in that folder (never the user's own log folder)
        """

    init(arguments: [String]) {
        var scripted = false
        var shot: String?
        var out: String?
        var scale = 2.0
        var smoke: Double?
        var selfTest = false
        var stuck = false
        var live = false
        var real = false
        var typed: [String] = []
        var haltAfter: Double?
        var restart = false
        var muted = false
        var expect: String?
        var noAudio = false
        var hidden = false
        var logFolder: String?
        var index = 0
        func value(after flag: String) -> String? {
            guard index + 1 < arguments.count else { return nil }
            index += 1
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--scripted", "--demo": scripted = true
            case "--selftest": selfTest = true
            case "--stuck": stuck = true
            case "--live": live = true
            case "--real": real = true
            case "--restart": restart = true
            case "--muted": muted = true
            case "--no-audio": noAudio = true
            case "--hidden": hidden = true
            case "--log":
                guard let path = value(after: argument) else {
                    self = .invalid("--log needs a folder.")
                    return
                }
                logFolder = path
            case "--type":
                guard let text = value(after: argument), !text.trimmingCharacters(in: .whitespaces).isEmpty else {
                    self = .invalid("--type needs a request in quotes.")
                    return
                }
                typed.append(text)
            case "--expect":
                guard let text = value(after: argument), !text.isEmpty else {
                    self = .invalid("--expect needs a text in quotes.")
                    return
                }
                expect = text
            case "--halt-after":
                guard let text = value(after: argument), let seconds = Double(text), seconds >= 0, seconds <= 60 else {
                    self = .invalid("--halt-after needs a number of seconds.")
                    return
                }
                haltAfter = seconds
            case "--allow-quicktime":
                self = .allowQuickTime
                return
            case "--help", "-h":
                self = .help
                return
            case "--shot":
                guard let name = value(after: argument) else {
                    self = .invalid("--shot needs a name. Try --shot list.")
                    return
                }
                shot = name
            case "--out":
                guard let path = value(after: argument) else {
                    self = .invalid("--out needs a file or folder.")
                    return
                }
                out = path
            case "--scale":
                guard let text = value(after: argument), let number = Double(text), number >= 1, number <= 4 else {
                    self = .invalid("--scale needs a number from 1 to 4.")
                    return
                }
                scale = number
            case "--smoke":
                // The number of seconds is optional.
                if index + 1 < arguments.count, let seconds = Double(arguments[index + 1]) {
                    index += 1
                    smoke = min(120, max(1, seconds))
                } else {
                    smoke = 0  // the default depends on the kind of run, see below
                }
            default:
                // macOS passes its own arguments (-NSDocumentRevisionsDebugMode, -psn_…) when it launches an app.
                if !argument.hasPrefix("-NS") && !argument.hasPrefix("-psn") && !argument.hasPrefix("-Apple") {
                    self = .invalid("Unknown argument \(argument).")
                    return
                }
                if !argument.hasPrefix("-psn") { index += 1 }  // these come as "-NSName value"
            }
            index += 1
        }
        if let shot {
            if shot != "list" && out == nil {
                self = .invalid("--shot \(shot) needs --out.")
            } else {
                self = .shot(name: shot, out: out, scale: scale)
            }
        } else if selfTest {
            self = .selfTest
        } else if let smoke {
            // A real session needs time to connect; the scripted one is quick.
            let seconds = smoke > 0 ? smoke : (real ? 15 : 4)
            var options = SmokeOptions(seconds: real ? seconds : min(30, seconds), stuck: stuck, live: live, picture: out)
            options.real = real
            options.typed = typed
            options.haltAfter = haltAfter
            options.restart = restart
            options.muted = muted
            options.expect = expect
            options.noAudio = noAudio
            options.hidden = hidden
            options.logFolder = logFolder
            self = .smoke(options)
        } else if real || !typed.isEmpty || restart || muted || haltAfter != nil || expect != nil || noAudio || hidden || logFolder != nil {
            self = .invalid("--real, --type, --halt-after, --restart, --muted, --expect, --no-audio, --hidden and --log go with --smoke.")
        } else {
            self = .app(scripted: scripted)
        }
    }
}
