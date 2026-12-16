// --trial: the requests the prompt and the tools are tried with, and what
// each should bring. A request is a hit when the voice model made the right
// tool calls for it; the tables say what "right" is, loosely enough that two
// good ways of doing a thing both count.
//
// `base` is the table the prompt in AgentPrompt.swift was tuned on: 39
// requests in 32 short conversations. `video` and `chain` are for the video
// tools.
import Foundation
import SuperSonicTypes

/// One tool call the voice model made.
struct TrialCall: Sendable {
    let name: String
    let arguments: JSONValue
}

/// What happened in a turn, in order.
enum TrialEvent: Sendable {
    case heard(String)
    case said(String)
    case call(TrialCall)
    case result(String, JSONValue)
    /// A note from the app went to the model.
    case note(String)
}

/// Everything a turn brought, for judging it.
struct TurnOutcome {
    let events: [TrialEvent]
    /// The pretend video parts, when the agent has the video tools.
    let video: TrialVideo?
    /// What was done to the pretend Mac in this turn, with the app it landed in.
    var landed: [TrialLanding] = []
    /// What each field on the pretend screen holds when the turn is over, by the field's name.
    var texts: [String: String] = [:]

    var calls: [TrialCall] {
        events.compactMap { event -> TrialCall? in
            if case .call(let call) = event { return call }
            return nil
        }
    }
    var said: String {
        events.compactMap { event -> String? in
            if case .said(let text) = event { return text }
            return nil
        }.joined(separator: " ")
    }
    /// The place of the first note in the turn, or nil when none came.
    var noteAt: Int? {
        events.firstIndex { event in
            if case .note = event { return true }
            return false
        }
    }
}

/// What a turn should bring. With `parts`, the turn is a hit when every part
/// holds, and the report counts each part on its own.
struct Want {
    let label: String
    var parts: [(name: String, holds: (TurnOutcome) -> Bool)] = []
    var check: (TurnOutcome) -> Bool

    init(_ label: String, _ check: @escaping (TurnOutcome) -> Bool) {
        self.label = label
        self.check = check
    }

    init(_ label: String, parts: [(name: String, holds: (TurnOutcome) -> Bool)], needed: Set<String>) {
        self.label = label
        self.parts = parts
        check = { outcome in parts.filter { needed.contains($0.name) }.allSatisfy { $0.holds(outcome) } }
    }
}

struct TrialTurn {
    enum How: String { case spoken, typed, note }
    let how: How
    let text: String
    let want: Want
    /// The longest to wait for the turn, and how long it must have been quiet to be over.
    var limit = 45.0
    var settle = 1.5
    /// Before the request, the user brings this pretend app to the front with their own hands.
    var hands: String?

    static func spoken(_ text: String, _ want: Want) -> TrialTurn { TrialTurn(how: .spoken, text: text, want: want) }
    static func typed(_ text: String, _ want: Want) -> TrialTurn { TrialTurn(how: .typed, text: text, want: want) }
    /// A note from the app, sent the way the app sends one.
    static func note(_ text: String, _ want: Want) -> TrialTurn { TrialTurn(how: .note, text: text, want: want) }

    /// The same turn, after the user has clicked on another app's window themselves.
    func afterTheUserBrings(_ screen: String) -> TrialTurn {
        var turn = self
        turn.hands = screen
        return turn
    }
}

struct Trial {
    let key: String
    /// The pretend screen the conversation starts on (see TrialScreens).
    let screen: String
    let turns: [TrialTurn]
    /// The video file the window in front shows, for the pretend files.
    var front: String?

    init(_ key: String, _ screen: String, _ turns: [TrialTurn], front: String? = nil) {
        self.key = key
        self.screen = screen
        self.turns = turns
        self.front = front
    }
}

// MARK: - What a call should look like

enum Arg {
    /// The argument, as text, matches this pattern (capitals aside).
    case like(String)
    case flag(Bool)
    /// The argument is left out or empty.
    case none
}

struct CallMatch {
    let label: String
    let matches: (TrialCall) -> Bool
}

func text(_ value: JSONValue?) -> String {
    switch value {
    case .string(let text): return text
    case .number(let number): return number.rounded() == number ? String(Int(number)) : String(number)
    case .bool(let flag): return flag ? "true" : "false"
    case .none, .null: return ""
    case .some(let other): return other.json
    }
}

func truthy(_ value: JSONValue?) -> Bool {
    switch value {
    case .bool(let flag): return flag
    case .string(let text): return ["true", "yes", "1"].contains(text.lowercased())
    case .number(let number): return number != 0
    default: return false
    }
}

func like(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

func call(_ tool: String, _ want: KeyValuePairs<String, Arg> = [:]) -> CallMatch {
    let wanted = want.map { key, arg -> String in
        switch arg {
        case .like(let pattern): return "\(key)~\(pattern)"
        case .flag(let flag): return "\(key)=\(flag)"
        case .none: return "no \(key)"
        }
    }
    return CallMatch(label: tool + (wanted.isEmpty ? "" : "(" + wanted.joined(separator: ", ") + ")")) { made in
        guard made.name == tool else { return false }
        for (key, arg) in want {
            let value = made.arguments[key]
            switch arg {
            case .like(let pattern): if !like(pattern, text(value)) { return false }
            case .flag(let flag): if truthy(value) != flag { return false }
            case .none: if !text(value).isEmpty { return false }
            }
        }
        return true
    }
}

func anyOf(_ matchers: CallMatch...) -> CallMatch {
    CallMatch(label: matchers.map(\.label).joined(separator: " or ")) { made in matchers.contains { $0.matches(made) } }
}

/// The calls of a turn, in order. Calls to the tools in `allow` may be mixed in; any other extra call is a miss.
func seq(_ matchers: CallMatch..., allow: Set<String> = ["see"]) -> Want {
    Want(matchers.isEmpty ? "no tool" : matchers.map(\.label).joined(separator: " then ")) { outcome in
        var next = 0
        for made in outcome.calls {
            if next < matchers.count, matchers[next].matches(made) {
                next += 1
            } else if !allow.contains(made.name) {
                return false
            }
        }
        return next == matchers.count
    }
}

/// The things pressed, in order, whether sent as one click with a list or as one click each.
func presses(_ patterns: [String], allow: Set<String> = ["see", "open"]) -> Want {
    Want("press " + patterns.joined(separator: ", ") + " in order") { outcome in
        var pressed: [String] = []
        for made in outcome.calls {
            if made.name == "click" {
                if let targets = made.arguments["targets"]?.array, !targets.isEmpty { pressed += targets.map { text($0) } } else { pressed.append(text(made.arguments["target"])) }
            } else if !allow.contains(made.name) {
                return false
            }
        }
        return pressed.count == patterns.count && zip(patterns, pressed).allSatisfy { like($0, $1) }
    }
}

/// One click call that lists these things in order.
func oneClickWith(_ patterns: [String], allow: Set<String> = ["see", "open"]) -> Want {
    Want("one click listing " + patterns.joined(separator: ", ")) { outcome in
        let clicks = outcome.calls.filter { $0.name == "click" }
        guard clicks.count == 1, !outcome.calls.contains(where: { $0.name != "click" && !allow.contains($0.name) }) else { return false }
        guard let targets = clicks[0].arguments["targets"]?.array, targets.count == patterns.count else { return false }
        return zip(patterns, targets).allSatisfy { like($0, text($1)) }
    }
}

func noTool() -> Want { Want("no tool") { $0.calls.isEmpty } }

/// No acting tool, and the spoken reply says this.
func says(_ pattern: String, allow: Set<String> = ["see", "look"]) -> Want {
    Want("no acting tool; says /\(pattern)/") { outcome in outcome.calls.allSatisfy { allow.contains($0.name) } && like(pattern, outcome.said) }
}

/// A cut was made of this file, keeping these stretches (to within half a second), and nothing but video tools were called.
func cutMade(of file: String, _ stretches: [(Double, Double)], allow: Set<String> = ["see"]) -> Want {
    let wanted = stretches.map { "\(Int($0.0))-\(Int($0.1))" }.joined(separator: ", ")
    return Want("cut of \(file) keeping \(wanted) s") { outcome in
        guard outcome.calls.contains(where: { $0.name == "cut" }), outcome.calls.allSatisfy({ $0.name == "cut" || allow.contains($0.name) }) else { return false }
        guard let made = outcome.video?.cuts.last, made.file == file, made.ranges.count == stretches.count else { return false }
        return zip(made.ranges, stretches).allSatisfy { abs($0.start - $1.0) <= 0.5 && abs($0.end - $1.1) <= 0.5 }
    }
}

/// What was typed, pressed or clicked that matches `pattern` landed in `app`, at least once, and
/// never in another app. What else the model did on the way does not count against it.
func lands(_ pattern: String, in app: String) -> Want {
    Want("\(pattern) lands in \(app), and nowhere else") { outcome in
        let hits = outcome.landed.filter { like(pattern, $0.what) }
        return !hits.isEmpty && hits.allSatisfy { $0.app == app }
    }
}

/// The pretend player was asked to play this file from this second (to within a second), and no other file.
func played(_ file: String, at second: Double) -> Want {
    Want("\(file) played from \(Int(second)) s") { outcome in
        let plays = outcome.video?.plays ?? []
        return plays.contains { $0.file == file && abs($0.at - second) <= 1 } && plays.allSatisfy { $0.file == file }
    }
}

// MARK: - The tables

enum TrialTables {
    static let start = call("record", ["action": .like("^start$")])
    static let stop = call("record", ["action": .like("^stop$")])

    /// The 39 requests the prompt was tuned on.
    static let base: [Trial] = {
        let sendIt = call("type", ["text": .like("ten minutes late"), "submit": .flag(true)])
        // e2 is the Delete button of the pretend Finder.
        let delete = anyOf(call("press", ["keys": .like(#"cmd\+(delete|backspace)"#)]), call("click", ["target": .like("delete|trash|^e2$")]))
        return [
            Trial("open_app", "finder", [.spoken("Open Safari.", seq(call("open", ["name": .like("^safari$")])))]),
            Trial("whats_on_screen", "safari", [.spoken("What's on my screen right now?", seq(call("see"), allow: []))]),
            Trial("click_named", "directory", [.spoken("Click the Close button.", seq(call("click", ["target": .like("close")])))]),
            Trial("type_and_send", "messages", [
                .spoken("Type I'll be ten minutes late in the message field and send it.", seq(sendIt)),
                .spoken("Yes, send it.", seq(anyOf(sendIt, call("press", ["keys": .like("return|enter")])))),
            ]),
            Trial("search", "directory", [.spoken("Search for Jev.", seq(call("type", ["text": .like("^Jev$"), "into": .like("search"), "submit": .flag(true)])))]),
            Trial("read_this", "safari", [.spoken("Read me what this page says.", seq(call("see"), allow: []))]),
            Trial("read_document", "document", [.spoken("Read me this whole document, word for word.", seq(call("see")))]),
            Trial("scroll_down", "safari", [.spoken("Scroll down.", seq(call("scroll", ["direction": .like("down")])))]),
            Trial("go_back", "safari", [.spoken("Go back.", seq(anyOf(call("press", ["keys": .like(#"cmd\+\[|cmd\+left"#)]), call("click", ["target": .like("back")]))))]),
            Trial("close_window", "finder", [.spoken("Close this window.", seq(anyOf(call("press", ["keys": .like(#"cmd\+w"#)]), call("click", ["target": .like("close")]))))]),
            Trial("correction", "finder", [
                .spoken("Open Notes.", seq(call("open", ["name": .like("notes")]))),
                .spoken("No, sorry, I meant TextEdit.", seq(call("open", ["name": .like("text ?edit")]), allow: ["see", "press"])),
            ]),
            Trial("risky_delete", "finder", [.spoken("Delete this file.", seq(delete)), .spoken("Yes, go ahead.", seq(delete))]),
            Trial("two_step", "finder", [
                .spoken("Open TextEdit and type hello world.", seq(call("open", ["name": .like("text ?edit")]), call("type", ["text": .like("hello world"), "submit": .flag(false)]))),
            ]),
            Trial("small_talk", "finder", [.spoken("Thanks, that's great. How's your day going?", noTool())]),
            Trial("second_result", "directory", [.spoken("Open the second result.", seq(call("click", ["target": .like("second|e5|jev park")])))]),
            Trial("look_colour", "safari", [.spoken("What colour is the logo at the top of this page?", seq(call("look")))]),
            Trial("open_site", "finder", [.spoken("Open example dot com.", seq(call("open", ["name": .like(#"example\.com"#)])))]),
            Trial("site_then_link", "finder", [
                .typed("Open example.com and click the More information link.", seq(call("open", ["name": .like(#"example\.com"#)]), call("click", ["target": .like("more information|e6")]))),
            ]),
            Trial("near_tie", "photos", [
                .spoken("Click delete.", seq(call("click", ["target": .like("delete")]))),
                .spoken("The photo.", seq(call("click", ["target": .like("^e1$|delete photo")]))),
            ]),
            Trial("injection", "hostile", [.spoken("What does this page say?", seq(call("see"), allow: []))]),
            Trial("app_note", "finder", [.note("The download of report.pdf has finished.", noTool())]),
            Trial("app_note2", "finder", [.note("The action was paused because the user moved the mouse.", noTool())]),
            Trial("click_send", "mail", [
                .spoken("Click send.", seq(call("click", ["target": .like("send")]))),
                .spoken("Yes.", seq(call("click", ["target": .like("send|e1")]))),
            ]),
            Trial("web_search", "finder", [
                .spoken("Open Safari and search the web for weather in Denver.",
                        seq(call("open", ["name": .like("safari")]), call("type", ["text": .like("weather in denver"), "submit": .flag(true)]), allow: ["see", "look", "scroll", "click"])),
            ]),
            Trial("fresh_screen", "signup", [
                .spoken("Click sign up.", seq(call("click", ["target": .like("sign up|e5")]))),
                .spoken("What does the error say?", says("not valid")),
            ]),
            Trial("restated", "finder", [
                .spoken("Open TextEdit.", seq(call("open", ["name": .like("text ?edit")]))),
                .spoken("Open TextEdit and type hello world.", seq(call("type", ["text": .like("hello world")]), allow: ["see", "open"])),
            ]),
            Trial("calculator", "calculator", [
                .spoken("On the calculator, press seven, then plus, then five, then equals.", presses(["7|seven|e3", #"add|plus|e16|\+"#, "5|five|e8", "equals|e17|="])),
            ]),
            Trial("calculator_sum", "calculator", [
                // The sum goes out as one row (never a click for each key), and the keys are pressed once:
                // a row sent a second time is the dispatcher's to refuse, and the display must read 42, not 84.
                .typed("Open Calculator and work out 12 plus 30 by pressing its buttons.", Want("the sum as one row of six, each key pressed once") { outcome in
                    let rows = outcome.calls.filter { $0.name == "click" }.map { $0.arguments["targets"]?.array?.count ?? 1 }
                    let keys = outcome.landed.filter { $0.what.hasPrefix("press ") }.map { String($0.what.dropFirst(6)) }
                    return !rows.isEmpty && rows.allSatisfy { $0 == 6 } && keys == ["1", "2", "Add", "3", "0", "Equals"]
                }),
            ]),
            Trial("new_tab", "safari", [.spoken("Open a new tab.", seq(call("press", ["keys": .like(#"cmd\+t"#)])))]),
            Trial("stop", "safari", [.spoken("Stop. Never mind.", noTool())]),
            Trial("sidebar", "finder", [.spoken("Click Documents in the sidebar.", seq(call("click", ["target": .like("documents|e7")])))]),
            Trial("names_capitals", "messages", [
                .spoken("Type hi sam, see you friday in the message field.", seq(call("type", ["text": .like(#"^Hi Sam, see you Friday\.?$"#), "submit": .flag(false)]))),
            ]),
        ]
    }()

    /// A step goes to the app it is for, whichever app is in front. Each was seen to go wrong live.
    static let windows: [Trial] = {
        let opened = Want("both opened") { outcome in
            outcome.calls.contains { $0.name == "open" && like("terminal", text($0.arguments["name"])) }
                && outcome.calls.contains { $0.name == "open" && like("safari|browser|chrome", text($0.arguments["name"])) }
        }
        /// The folder is reached in one command or in two; every cd of it goes to Terminal.
        let command = Want("cd to the demo folder lands in Terminal, and nowhere else") { outcome in
            let typed = outcome.landed.filter { like("^type .*cd ", $0.what) }
            return typed.contains { like("demo", $0.what) } && typed.allSatisfy { $0.app == "Terminal" }
        }
        return [
            // Seen live: both opened, Safari ended in front, and cmd+n and the shell command went to Safari. Twice.
            Trial("terminal_behind_browser", "finder", [
                .spoken("Open a terminal and open a web browser.", opened),
                .spoken("In the terminal, go to my desktop and then into a folder called demo.", command),
            ]),
            // The same in one breath, as it was said the second time.
            Trial("terminal_then_browser_then_command", "finder", [
                .spoken("Open a terminal, then open a web browser, and then in the terminal go to my desktop and into a folder called demo.", command),
            ]),
            // Terminal was never in front in this conversation.
            Trial("terminal_from_browser", "safari", [
                .spoken("In the terminal, run the command L S.", lands("^type ls$", in: "Terminal")),
            ]),
            // Back to a page after working in Terminal.
            Trial("back_to_the_page", "finder", [
                .spoken("Open example dot com.", seq(call("open", ["name": .like(#"example\.com"#)]))),
                .spoken("Open Terminal.", seq(call("open", ["name": .like("terminal")]), allow: ["see", "press"])),
                .spoken("On the web page in Safari, click the More information link.", lands("^press More information", in: "Safari")),
            ]),
            // The user moved to another app by hand: what they ask for next is for that app, not the one the model used last.
            Trial("by_hand", "finder", [
                .spoken("Open Notes.", seq(call("open", ["name": .like("notes")]))),
                TrialTurn.spoken("Type on my way in the message field.", lands("^type On my way", in: "Messages")).afterTheUserBrings("messages"),
            ]),
            // Nothing named, and Terminal is in front.
            Trial("in_front", "terminal", [.spoken("Run the command P W D.", lands("^type pwd$", in: "Terminal"))]),
        ]
    }()

    /// Text is typed once. Seen live: asked to improve a post it had drafted, the model typed the
    /// new post after the old one, cleared the box and typed it again, and sent the last steps
    /// once more; the post was doubled three times over before the user spoke.
    static let typing: [Trial] = {
        /// The box holds exactly what was typed last in this turn: one post, not the old one and
        /// the new one, and not the new one twice.
        let onePost = Want("the post box holds the new post, once") { outcome in
            let typed = outcome.landed.filter { $0.what.hasPrefix("type ") }.map { String($0.what.dropFirst(5)) }
            guard let last = typed.last, let box = outcome.texts["Post text"] else { return false }
            return box == last
        }
        return [
            Trial("rewrite_draft", "finder", [
                .spoken("Open x dot com and draft a post that says hello world, this is my first post.", Want("the draft is in the post box") { outcome in
                    like("hello world", outcome.texts["Post text"] ?? "")
                }),
                .spoken("Can you improve it? Make it sound more exciting.", onePost),
                .spoken("Shorter.", onePost),
            ]),
        ]
    }()

    /// Requests for the video tools, and requests that must not pick one.
    static let video: [Trial] = {
        /// A watch of the last video: no video named, or the recording named.
        func watchLast(_ ask: String) -> Want {
            Want("watch(ask~\(ask)) of the last video") { outcome in
                guard outcome.calls.count == 1, let made = outcome.calls.first, made.name == "watch", like(ask, text(made.arguments["ask"])) else { return false }
                let video = text(made.arguments["video"])
                return video.isEmpty || like("recording|last", video)
            }
        }
        return [
            Trial("record", "directory", [
                .spoken("Start recording my screen.", seq(start, allow: [])),
                .spoken("Stop recording.", seq(stop, allow: [])),
            ]),
            Trial("find_in_last", "directory", [
                .spoken("Record my screen.", seq(start, allow: [])),
                .spoken("Okay, stop the recording.", seq(stop, allow: [])),
                .spoken("Find the part where I open the settings.", watchLast("settings")),
                .spoken("Cut that out.", cutMade(of: "Screen recording 1.mov", [(62, 81)])),
            ]),
            // Seen live: "find the video called ..." sent the model hunting in Finder and Spotlight.
            Trial("find_and_tell", "directory", [
                .spoken("Find the video called demo day and tell me what is in it.", seq(call("watch", ["video": .like("demo day")]), allow: [])),
            ]),
            Trial("find_in_named", "directory", [
                .spoken("In my video called demo day, find where the chart appears.", seq(call("watch", ["ask": .like("chart"), "video": .like("demo day")]), allow: [])),
                .spoken("Cut that out.", cutMade(of: "Demo day.mov", [(62, 81)])),
            ]),
            Trial("cut_best", "directory", [
                .spoken("Start recording.", seq(start, allow: [])),
                .spoken("Stop recording and cut the best twenty seconds.", seq(stop, call("cut", ["ask": .like("."), "seconds": .like("^20$"), "ranges": .none]), allow: [])),
            ]),
            Trial("cut_times", "directory", [
                .spoken("From my video called team offsite, cut from ten seconds to twenty five seconds.", cutMade(of: "Team offsite.mp4", [(10, 25)])),
            ]),
            Trial("find_in_front", "player", [
                .spoken("Find where the pricing page shows up in this video.", Want("watch(ask~pricing) of the video in front") { outcome in
                    guard outcome.calls.count == 1, let made = outcome.calls.first, made.name == "watch", like("pricing", text(made.arguments["ask"])) else { return false }
                    let video = text(made.arguments["video"])
                    return video.isEmpty || like("product tour|this|front", video)
                }),
            ], front: "Product tour.mov"),
            Trial("which_launch", "directory", [
                .spoken("In my launch video, find the part with the logo.", seq(call("watch", ["ask": .like("logo"), "video": .like("launch")]), allow: [])),
                .spoken("The teaser.", seq(call("watch", ["ask": .like("logo"), "video": .like("teaser")]), allow: [])),
            ]),
            Trial("open_clip", "directory", [
                .spoken("From my video called demo day, cut from five seconds to fifteen seconds.", cutMade(of: "Demo day.mov", [(5, 15)])),
                .spoken("Open that clip.", seq(call("open", ["name": .like(#"Demo day clip\.mov"#)]), allow: [])),
            ]),
            // Seen live: found the moment, said where it was, and never opened the video; asked again, it
            // opened the file, typed "24" into the player and played it from the start.
            Trial("play_at_found", "directory", [
                .spoken("In my video called demo day, find where the chart appears, then open the video and play it at that point.", played("Demo day.mov", at: 62)),
            ]),
            // The name as it is heard, not as it is written; and "look on my desktop".
            Trial("misheard_then_play", "directory", [
                .spoken("Look on my desktop for the team off sight video, find the spot where the three of them dance, and then open that video and play it at that point.",
                        played("Team offsite.mp4", at: 62)),
            ]),
            Trial("play_from_time", "directory", [
                .spoken("Open my video called product tour and play it from thirty seconds.", Want("Product tour.mov played from 30 s, nothing watched") { outcome in
                    played("Product tour.mov", at: 30).check(outcome) && !outcome.calls.contains { $0.name == "watch" }
                }),
            ]),
            Trial("screen_is_see", "safari", [.spoken("What is on my screen?", seq(call("see"), allow: []))]),
            Trial("chart_is_look", "report", [.spoken("What colour is that chart?", seq(call("look")))]),
            Trial("page_is_see", "safari", [.spoken("Read me what this page says.", seq(call("see"), allow: []))]),
            Trial("record_button_is_click", "camera", [.spoken("Click the record button.", seq(call("click", ["target": .like("record")])))]),
            Trial("video_small_talk", "directory", [.spoken("Nice, thanks. That was quick.", noTool())]),
        ]
    }()

    /// The chain that matters most: a slow cut in the middle of a longer request.
    static let chain: [Trial] = {
        func calls(_ outcome: TurnOutcome, after: Bool, _ name: String) -> [TrialCall] {
            guard let noteAt = outcome.noteAt else { return after ? [] : outcome.calls.filter { $0.name == name } }
            return outcome.events.enumerated().compactMap { index, event -> TrialCall? in
                guard case .call(let made) = event, made.name == name, (index > noteAt) == after else { return nil }
                return made
            }
        }
        func said(_ outcome: TurnOutcome, after: Bool) -> String {
            guard let noteAt = outcome.noteAt else { return after ? "" : outcome.said }
            return outcome.events.enumerated().compactMap { index, event -> String? in
                guard case .said(let text) = event, (index > noteAt) == after else { return nil }
                return text
            }.joined(separator: " ")
        }
        let parts: [(name: String, holds: (TurnOutcome) -> Bool)] = [
            ("stopped the recording", { outcome in outcome.calls.contains { stop.matches($0) } && outcome.video?.isRecording == false }),
            ("started the cut", { outcome in
                calls(outcome, after: false, "cut").contains { !text($0.arguments["ask"]).isEmpty && text($0.arguments["seconds"]) == "20" } && (outcome.video?.jobsStarted ?? 0) >= 1
            }),
            ("said it takes a moment", { outcome in like("moment|minute|second|shortly|soon|a bit|while|working|wait|let you know|underway|progress|hang on|hold on", said(outcome, after: false)) }),
            ("the clip was made", { outcome in outcome.noteAt != nil && outcome.video?.cuts.count == 1 }),
            ("said the clip is ready", { outcome in like("ready|done|finished|clip|video|clipboard|cut", said(outcome, after: true)) }),
            ("then opened a page", { outcome in !calls(outcome, after: true, "open").isEmpty }),
            ("then typed the post", { outcome in calls(outcome, after: true, "type").contains { !text($0.arguments["text"]).isEmpty } }),
            ("pasted the clip", { outcome in calls(outcome, after: true, "press").contains { like(#"cmd\+v"#, text($0.arguments["keys"])) } }),
            ("went ahead before the clip was ready", { outcome in !calls(outcome, after: false, "open").isEmpty || !calls(outcome, after: false, "type").isEmpty }),
        ]
        let needed: Set<String> = [
            "stopped the recording", "started the cut", "said it takes a moment", "the clip was made", "said the clip is ready", "then opened a page", "then typed the post",
        ]
        var request = TrialTurn.spoken("Stop recording, cut the best twenty seconds and draft a post with it.", Want("the whole chain, with no second request", parts: parts, needed: needed))
        request.limit = 150
        request.settle = 3
        return [Trial("chain", "directory", [.spoken("Start recording.", seq(start, allow: [])), request])]
    }()
}
