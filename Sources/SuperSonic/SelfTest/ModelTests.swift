// Checks of the plain types: shortcuts, Esc twice, levels, the display
// model, the menu, the command line.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension SelfTest {
    static func hotkeys(_ t: inout TestLog) {
        t.group("hotkeys")
        func parse(_ text: String) -> Result<Hotkey, Hotkey.ParseError> {
            do { return .success(try Hotkey(parsing: text)) } catch { return .failure(error as! Hotkey.ParseError) }
        }
        let wanted = Hotkey(key: "s", modifiers: [.control, .option])
        t.equal(parse("ctrl+opt+s"), .success(wanted), "the stored form parses")
        t.equal(parse("Option + Control + S"), .success(wanted), "order, case and spaces do not matter")
        t.equal(parse("⌃⌥S"), .success(wanted), "the symbols parse")
        t.equal(parse("control+alt+s"), .success(wanted), "long names and alt parse")
        t.equal(parse("cmd+shift+f5"), .success(Hotkey(key: "f5", modifiers: [.command, .shift])), "function keys parse")
        t.equal(parse("ctrl+esc"), .success(Hotkey(key: "escape", modifiers: [.control])), "esc is escape")

        t.equal(parse(""), .failure(.empty), "empty is refused")
        t.equal(parse("ctrl+opt"), .failure(.noKey), "modifiers alone are refused")
        t.equal(parse("ctrl+a+b"), .failure(.twoKeys("a", "b")), "two keys are refused")
        t.equal(parse("ctrl+hyper"), .failure(.unknownKey("hyper")), "an unknown key is refused")
        t.equal(parse("opt+s"), .failure(.needsControlOrCommand), "Option alone would fire while typing")
        t.equal(parse("shift+opt+m"), .failure(.needsControlOrCommand), "Shift and Option alone are refused")
        t.equal(parse("cmd+space"), .failure(.reserved("⌘Space")), "Spotlight's shortcut is refused")
        t.equal(parse("cmd+q"), .failure(.reserved("⌘Q")), "Quit's shortcut is refused")
        t.equal(parse("ctrl+opt+space"), .failure(.reserved("⌃⌥Space")), "the input-source shortcut is refused")

        t.equal(wanted.display, "⌃⌥S", "shown the way macOS menus show it")
        t.equal(Hotkey(key: "space", modifiers: [.command, .shift, .option, .control]).display, "⌃⌥⇧⌘Space", "modifier order is ⌃⌥⇧⌘")
        t.equal(wanted.keycaps, ["⌃", "⌥", "S"], "keycaps are one per key")
        t.equal(wanted.stored, "ctrl+opt+s", "the stored form is canonical")
        t.equal(wanted.keyCode, 1, "S is key code 1")
        t.equal(Hotkey.defaultMute.keyCode, 46, "M is key code 46")
        t.equal(wanted.menuKeyEquivalent, "s", "a letter can be shown in a menu")
        t.equal(Hotkey(key: "f5", modifiers: [.control]).menuKeyEquivalent, "", "a function key is not given to the menu as a letter")

        // The defaults must survive their own rules, or a fresh install would have no shortcuts.
        for hotkey in [Hotkey.defaultToggle, Hotkey.defaultMute] {
            t.equal(parse(hotkey.stored), .success(hotkey), "default \(hotkey.display) parses back to itself")
            t.check(hotkey.keyCode != nil, "default \(hotkey.display) has a key code")
        }
        t.check(Hotkey.defaultToggle != Hotkey.defaultMute, "the two defaults differ")
        t.equal(HotkeyCenter.carbonModifiers([.control, .option]), 0x1800, "Control and Option in Carbon's bits")
        t.equal(HotkeyCenter.carbonModifiers([.command, .shift]), 0x0300, "Command and Shift in Carbon's bits")
    }

    static func doubleTap(_ t: inout TestLog) {
        t.group("esc twice")
        var detector = DoubleTapDetector(window: 0.6)
        t.check(!detector.tap(at: 10.0), "one press does nothing")
        t.check(detector.tap(at: 10.4), "a second press inside the window fires")
        t.check(!detector.tap(at: 10.5), "a third press starts a new pair instead of firing again")
        t.check(detector.tap(at: 10.9), "and the fourth completes it")

        var slow = DoubleTapDetector(window: 0.6)
        _ = slow.tap(at: 1.0)
        t.check(!slow.tap(at: 1.7), "two presses too far apart do not fire")
        t.check(slow.tap(at: 2.0), "but the late press counts as the first of a new pair")

        var broken = DoubleTapDetector(window: 0.6)
        _ = broken.tap(at: 5.0)
        broken.reset()
        t.check(!broken.tap(at: 5.2), "another key in between breaks the pair")
    }

    static func levels(_ t: inout TestLog) {
        t.group("levels")
        var track = LevelTrack(capacity: 4)
        t.equal(track.samples, [0, 0, 0, 0], "starts silent, at full length")
        track.note(0.2)
        track.note(0.9)
        track.note(0.4)
        track.tick()
        t.equal(track.samples, [0.9, 0, 0, 0], "a tick commits the loudest level since the last one, newest first")
        track.tick()
        t.check(track.latest < 0.9 && track.latest > 0.5, "silence falls away gradually, not at once (\(track.latest))")
        t.equal(track.samples.count, 4, "the length never changes")
        track.note(7)
        track.tick()
        t.equal(track.latest, 1, "levels above 1 are clamped")
        track.note(.nan)
        track.note(-3)
        track.tick()
        t.check(track.latest.isFinite && track.latest >= 0 && track.latest <= 1, "not-a-number and negative levels are made safe")
        for _ in 0..<40 { track.tick() }
        t.equal(track.latest, 0, "long silence reaches exactly zero")

        let history = LevelHistory()
        history.note(mic: 0.5, speaker: 0.25)
        history.tick()
        t.equal(history.mic.latest, 0.5, "the microphone has its own track")
        t.equal(history.speaker.latest, 0.25, "the speaker has its own track")
    }

    static func display(_ t: inout TestLog) {
        t.group("display")
        func show(_ status: AgentStatus) -> HUDDisplay { HUDDisplay(status: status) }

        // Each phase: its word, its colour, its motion.
        let expected: [(AgentPhase, String, Tone, WaveMode)] = [
            (.off, "OFF", .quiet, .flat), (.connecting, "CONNECTING", .both, .scan), (.listening, "LISTENING", .you, .idle),
            (.hearing, "HEARING YOU", .you, .mic), (.thinking, "THINKING", .both, .shimmer),
            (.speaking, "SPEAKING", .sonic, .speaker), (.acting, "ACTING", .sonic, .streak), (.error, "PROBLEM", .alert, .flat),
        ]
        for (phase, title, tone, wave) in expected {
            let display = show(AgentStatus(phase: phase, heard: "h", saying: "s", doing: "d"))
            t.equal(display.title, title, "\(phase) is titled")
            t.equal(display.tone, tone, "\(phase) has its colour")
            t.equal(display.wave, wave, "\(phase) has its motion")
            t.equal(display.lines.filter(\.leads).count, 1, "\(phase) has exactly one leading line")
            t.check(display.lines.first?.leads == true, "\(phase): the leading line comes first")
            t.check(display.lines.count <= HUDDisplay.maxLines, "\(phase) never has more than \(HUDDisplay.maxLines) lines")
            t.equal(display.running, phase != .off && phase != .error, "\(phase): running is right")
        }

        t.equal(show(AgentStatus(phase: .speaking, heard: "open mail", saying: "Opening Mail.")).lines.map(\.kind), [.sonic, .you], "speaking leads with what it says, then what it heard")
        t.equal(show(AgentStatus(phase: .acting, heard: "send it", doing: "Clicking Send")).lines.first, CaptionLine(kind: .doing, text: "Clicking Send", leads: true), "acting leads with what it is doing")
        t.equal(show(AgentStatus(phase: .hearing)).lines.first?.text, "…", "hearing with no words yet still shows something")
        t.equal(show(AgentStatus(phase: .listening)).lines.first?.kind, .hint, "listening with nothing said invites the user")
        t.equal(show(AgentStatus(phase: .listening, saying: "Done.")).lines.first, CaptionLine(kind: .sonic, text: "Done.", leads: true), "listening keeps the last thing it said")
        t.equal(show(AgentStatus(phase: .off)).lines.first?.text, "Press ⌃⌥S to start.", "off says how to start, with the real shortcut")
        t.equal(HUDDisplay(status: AgentStatus(phase: .off), toggle: Hotkey(key: "j", modifiers: [.command, .control])).lines.first?.text, "Press ⌃⌘J to start.", "a changed shortcut is the one shown")

        let muted = show(AgentStatus(phase: .listening, muted: true))
        t.equal(muted.title, "MUTED", "muted while listening says so")
        t.equal(muted.wave, .flat, "muted shows a still waveform")
        t.check(muted.lines.first?.text.contains("⌃⌥M") == true, "muted says how to unmute")
        t.check(show(AgentStatus(phase: .speaking, muted: true)).muted, "muted is carried in other phases")

        let failed = show(AgentStatus(phase: .error, error: "No AWS sign-in."))
        t.equal(failed.lines.first, CaptionLine(kind: .error, text: "No AWS sign-in.", leads: true), "an error leads with its own words")
        t.check(!failed.running, "a failed session is not running")
        t.equal(show(AgentStatus(phase: .error)).lines.first?.text, "Something went wrong and the session stopped.", "an error without words still says something")
        t.equal(show(AgentStatus(phase: .speaking, error: "Lost the stream.")).phase, .error, "an error set on another phase is still shown as an error")

        let noticed = show(AgentStatus(phase: .speaking, heard: "a", saying: "b", notice: "Reconnecting"))
        t.equal(noticed.lines.last, CaptionLine(kind: .notice, text: "Reconnecting", leads: false), "a notice is added as the last line")
        let crowded = show(AgentStatus(phase: .error, notice: "y", error: "x"))
        t.check(!crowded.lines.contains { $0.kind == .notice }, "a notice does not push itself into an error")

        // What the agent says it is doing, while the model itself is silent.
        let looking = show(AgentStatus(phase: .thinking, heard: "is there a dog in this photo", doing: "Looking at the screen"))
        t.equal(looking.title, "LOOKING", "a look at the screen is named, not shown as plain thinking")
        t.equal(looking.wave, .scan, "and has a motion of its own")
        t.equal(looking.lines.first, CaptionLine(kind: .doing, text: "Looking at the screen", leads: true), "what it is doing leads")
        t.equal(looking.lines.dropFirst().first?.kind, .you, "with what was asked under it")
        t.equal(show(AgentStatus(phase: .thinking, doing: "Looking for the Send button")).title, "LOOKING", "looking for something is looking too")
        t.equal(show(AgentStatus(phase: .thinking, doing: "Reading the screen")).title, "READING", "reading the screen is named")
        let waiting = show(AgentStatus(phase: .thinking, heard: "click send", doing: "Waiting for you"))
        t.equal(waiting.title, "WAITING FOR YOU", "waiting for the user's hands is named")
        t.equal(waiting.tone, .you, "in the user's colour, because it is the user's move")
        t.check(waiting.lines.first?.text.contains("hands") == true, "and says what it is waiting for")
        t.equal(show(AgentStatus(phase: .thinking, doing: "Pondering")).title, "THINKING", "any other work is thinking")
        let stopped = show(AgentStatus(phase: .listening, doing: "Stopped", notice: "Stopped."))
        t.equal(stopped.title, "STOPPED", "after Esc twice the display says stopped")
        t.equal(stopped.lines.count, 1, "once, not twice (the notice only repeats it)")
        t.equal(show(AgentStatus(phase: .thinking, doing: "Stopped")).title, "STOPPED", "also while a tool is still winding down")
        t.equal(show(AgentStatus(phase: .listening, notice: "Reconnecting")).lines.last?.kind, .notice, "a notice that says something new is kept")

        // A failure that says what to run is long, and must arrive whole.
        let signIn = FixedSignIn(found: false).report(AWSSettings(profile: "sandbox")).message
        let longFailure = show(AgentStatus(phase: .error, error: signIn))
        t.check(signIn.count > HUDDisplay.maxCharacters, "(the sign-in failure really is longer than an ordinary caption)")
        t.equal(longFailure.lines.first?.text, CommandText.plain(signIn), "a long failure is shown whole, with its commands, without the backticks")
        t.equal(longFailure.lines.count, 1, "and gets the whole sheet")
        t.equal(show(AgentStatus(phase: .error, error: "No network.")).lines.count, 2, "a short failure keeps the line that says how to try again")

        t.equal(HUDDisplay.clean("  two\n\n words \t here ", keep: .head), "two words here", "line breaks and runs of spaces are tidied")
        let long = (1...80).map { "word\($0)" }.joined(separator: " ")
        let head = HUDDisplay.clean(long, keep: .head)
        let tail = HUDDisplay.clean(long, keep: .tail)
        t.check(head.count <= HUDDisplay.maxCharacters && head.hasPrefix("word1 ") && head.hasSuffix("…"), "long text keeps its start")
        t.check(tail.count <= HUDDisplay.maxCharacters && tail.hasSuffix("word80") && tail.hasPrefix("…word"), "long speech keeps its newest words, from a whole word")

        // The highlight.
        let rect = CGRect(x: 10, y: 20, width: 30, height: 40)
        t.equal(HUDDisplay.target(for: AgentStatus(phase: .acting, target: rect)), rect, "a target is shown while acting")
        t.equal(HUDDisplay.target(for: AgentStatus(phase: .off, target: rect)), nil, "no highlight is left behind after Stop")
        t.equal(HUDDisplay.target(for: AgentStatus(phase: .error, target: rect, error: "x")), nil, "nor after a failure")
        t.equal(HUDDisplay.target(for: AgentStatus(phase: .acting, target: CGRect(x: 1, y: 1, width: 0, height: 5))), nil, "an empty rectangle is not a target")
        t.equal(HUDDisplay.target(for: AgentStatus(phase: .acting, target: .null)), nil, "a null rectangle is not a target")
    }

    static func pacing(_ t: inout TestLog) {
        t.group("captions keep pace with the voice")
        let first = "You have a Finder window open to a folder called holiday photos."
        let second = "It contains a long list of files and folders."
        let rate = SpeechPacer.charactersPerSecond
        var pacer = SpeechPacer()
        t.equal(pacer.caption(at: 0), "", "nothing said, nothing shown")
        // The whole reply arrives at once, as it does from the service; the voice then takes seconds to say it.
        pacer.update(saying: first + " " + second, now: 100)
        t.equal(pacer.caption(at: 100), first, "the first sentence shows when the reply arrives, not the last")
        let due = 100 + Double(first.count) / rate
        t.equal(pacer.caption(at: due - 0.2), first, "and stays while the voice is still saying it")
        t.equal(pacer.caption(at: due + 0.05), second, "the second sentence shows when the voice is due to reach it")
        t.equal(pacer.ending, second, "the last sentence is what stays once the voice has finished")

        // A reply that grows sentence by sentence keeps the timing of what is already being said.
        var growing = SpeechPacer()
        growing.update(saying: first, now: 10)
        growing.update(saying: first + "  " + second, now: 11)
        t.equal(growing.caption(at: 11.5), first, "a sentence that arrives early waits its turn")
        t.equal(growing.caption(at: 10 + Double(first.count) / rate + 0.05), second, "and follows the first at speaking pace")
        var late = SpeechPacer()
        late.update(saying: first, now: 10)
        late.update(saying: first + " " + second, now: 30)
        t.equal(late.caption(at: 29.9), first, "nothing changes before more words arrive")
        t.equal(late.caption(at: 30), second, "a sentence that arrives after a pause shows at once")
        late.update(saying: "Done.", now: 40)
        t.equal(late.caption(at: 40), "Done.", "a new reply starts again")
        t.equal(late.ending, "Done.", "and nothing of the old one is left")
        late.update(saying: "", now: 41)
        t.equal(late.caption(at: 41), "", "cleared (Esc twice, or the user talked over it): nothing is shown")

        // Long sentences are cut into pieces that fit the display.
        let long = "It contains a long list of files and folders, including things like a read me, a package file, a licence, and several folders of pictures that were added last week by somebody else"
        let pieces = SpeechPacer.pieces(of: long)
        t.check(pieces.count >= 2, "a long sentence is cut (\(pieces.count) pieces)")
        t.check(pieces.allSatisfy { $0.count <= SpeechPacer.longest && !$0.isEmpty }, "no piece is longer than the display can show")
        t.equal(pieces.joined(separator: " "), long, "no word is lost or repeated")
        t.check(pieces.first?.hasSuffix(",") == true, "the cut is at a comma when there is one in reach")
        let unbroken = String(repeating: "a", count: 250)
        t.equal(SpeechPacer.pieces(of: unbroken).joined(), unbroken, "even a text with no spaces is cut without losing anything")
        t.equal(SpeechPacer.pieces(of: "  One.   Two?  Three!  "), ["One.", "Two?", "Three!"], "sentences end at a full stop, question mark or exclamation mark")
        t.equal(SpeechPacer.pieces(of: "Version 2.5 is out. See example.com for more."), ["Version 2.5 is out.", "See example.com for more."], "a dot inside a number or a name does not end a sentence")
    }

    static func steadiness(_ t: inout TestLog) {
        t.group("the display holds steady between steps")
        func title(_ status: AgentStatus) -> String { HUDDisplay(status: status).title }
        let thinking = AgentStatus(phase: .thinking, heard: "work out 12 plus 30")
        var hold = DisplayHold()
        t.equal(hold.shown(for: thinking, now: 0), thinking, "plain thinking is shown as it is")
        // A real string of clicks: acting for 0.15 s, plain thinking for 0.01 s, acting again.
        let one = AgentStatus(phase: .acting, heard: "work out 12 plus 30", doing: "Clicking 1", target: CGRect(x: 1, y: 2, width: 3, height: 4))
        let two = AgentStatus(phase: .acting, heard: "work out 12 plus 30", doing: "Clicking 2")
        t.equal(hold.shown(for: one, now: 1.00), one, "a step shows at once")
        let between = hold.shown(for: thinking, now: 1.15)
        t.equal(title(between), "ACTING", "between two steps the display's word does not flip back to THINKING")
        t.equal(between.doing, "Clicking 1", "and still says what was just done")
        t.equal(between.target, nil, "but the target is the agent's to clear (the highlight has its own rule for staying)")
        t.check(hold.isHolding, "it knows it is holding, so it is looked at again")
        t.equal(hold.shown(for: two, now: 1.16), two, "the next step takes over at once")
        t.equal(title(hold.shown(for: thinking, now: 1.30)), "ACTING", "and is held in its turn")
        t.equal(title(hold.shown(for: thinking, now: 1.30 + DisplayHold.seconds - 0.05)), "ACTING", "for a little over half a second")
        t.equal(hold.shown(for: thinking, now: 1.30 + DisplayHold.seconds + 0.01), thinking, "then, if nothing else has come, it is thinking again")
        t.check(!hold.isHolding, "and nothing is held any more")

        // A step too quick to read: "Reading the screen" lasts seven hundredths of a second.
        let reading = AgentStatus(phase: .thinking, doing: "Reading the screen")
        _ = hold.shown(for: reading, now: 5.00)
        t.equal(title(hold.shown(for: thinking, now: 5.07)), "READING", "a step that was over in a blink stays long enough to be read")

        // News is never held back.
        let speaking = AgentStatus(phase: .speaking, saying: "The answer is forty two.")
        _ = hold.shown(for: one, now: 8.0)
        _ = hold.shown(for: thinking, now: 8.1)
        t.equal(hold.shown(for: speaking, now: 8.2), speaking, "the voice shows at once")
        t.equal(hold.shown(for: thinking, now: 8.3), thinking, "and the old step does not come back after it")
        for news in [AgentStatus(phase: .listening), AgentStatus(phase: .hearing), AgentStatus(phase: .off), AgentStatus(phase: .error, error: "x")] {
            _ = hold.shown(for: one, now: 9.0)
            _ = hold.shown(for: thinking, now: 9.1)
            t.equal(hold.shown(for: news, now: 9.2), news, "\(news.phase) shows at once, whatever was being held")
            t.check(!hold.isHolding, "\(news.phase) ends the holding")
        }
    }

    static func catalog(_ t: inout TestLog) {
        t.group("catalog")
        let voices = Catalog.voices
        t.check(voices.count >= 2, "the voices come from the voice module (\(voices.count) of them)")
        t.check(voices.contains { $0.id == Catalog.defaultVoice }, "the default voice is one of them")
        t.equal(Set(voices.map(\.id)).count, voices.count, "no voice is listed twice")
        t.check(voices.allSatisfy { $0.id == $0.id.lowercased() && !$0.id.isEmpty }, "every id is lower case, as the service wants")
        t.check(voices.allSatisfy { !$0.name.isEmpty && !$0.language.isEmpty }, "every voice has a name and a language to show")
        if let first = voices.first {
            t.equal(Catalog.voice(" \(first.name.uppercased()) "), first.id, "a stored voice is matched whatever its capitals")
        }
        t.equal(Catalog.voice("nobody"), Catalog.defaultVoice, "an unknown voice becomes the default")
        t.equal(Catalog.voice(""), Catalog.defaultVoice, "so does none")

        t.equal(Set(Catalog.regions.map(\.id)), ["us-east-1", "us-west-2", "eu-north-1", "ap-northeast-1"], "the Regions are the four with Nova Sonic")
        t.check(Catalog.regions.allSatisfy { !$0.place.isEmpty }, "each with a place name")
        t.check(Catalog.isRegion(Catalog.defaultRegion), "the default Region is one of them")

        let models = Catalog.visionModels
        t.equal(models.first?.id, Catalog.automaticVision, "Automatic comes first")
        let geography = ["us.", "eu.", "apac.", "jp.", "au.", "ca.", "global."]
        t.check(models.allSatisfy { model in !geography.contains { model.id.hasPrefix($0) } }, "no vision model is offered with a geography in its id: SonicKit adds the right one for the Region")
        t.check(models.contains { $0.id == ModuleFacts.defaultVisionModel }, "the model SonicKit uses by default is on the list by name")
        t.check(!ModuleFacts.defaultVisionModel.isEmpty && !geography.contains { ModuleFacts.defaultVisionModel.hasPrefix($0) }, "and is itself a base id")
        t.equal(Set(models.map(\.id)).count, models.count, "no model is listed twice")
        t.equal(Catalog.visionModel(Catalog.automaticVision), nil, "Automatic gives the session no model id")
        t.equal(Catalog.visionModel("  "), nil, "nor does a blank")
        t.equal(Catalog.visionModel("amazon.nova-pro-v1:0"), "amazon.nova-pro-v1:0", "a chosen model is passed on as it is")
        t.check(AppController.hiddenKeysNotice(.defaultToggle).contains("⌃⌥S"), "the note about a password field names the shortcut that still works")
    }

    static func menu(_ t: inout TestLog) {
        t.group("menu")
        func entries(_ status: AgentStatus, finished: Bool = true, missing: [OnboardingStep] = []) -> [MenuEntry] {
            MenuModel.entries(MenuState(display: HUDDisplay(status: status), onboardingFinished: finished, missingPermissions: missing))
        }
        func title(_ action: MenuAction, in entries: [MenuEntry]) -> String? {
            entries.first { $0.kind == .action(action) }?.title
        }
        let off = entries(AgentStatus(phase: .off))
        t.equal(title(.toggle, in: off), "Start", "off offers Start")
        t.equal(off.first { $0.kind == .action(.toggle) }?.hotkey, .defaultToggle, "Start shows its shortcut")
        t.equal(off.first { $0.kind == .action(.mute) }?.hotkey, .defaultMute, "Mute shows its shortcut")
        t.equal(off.first?.title, "SuperSonic: off", "the first line says the state")
        for phase in [AgentPhase.connecting, .listening, .hearing, .thinking, .speaking, .acting] {
            t.equal(title(.toggle, in: entries(AgentStatus(phase: phase))), "Stop", "\(phase) offers Stop")
        }
        t.equal(title(.toggle, in: entries(AgentStatus(phase: .error, error: "x"))), "Start", "after a failure it offers Start again")
        t.equal(entries(AgentStatus(phase: .listening, muted: true)).first { $0.kind == .action(.mute) }?.checked, true, "Mute is ticked while muted")
        t.equal(off.first { $0.kind == .action(.mute) }?.checked, false, "and not otherwise")

        t.check(title(.setup, in: off) == nil, "no setup entry once onboarding is finished and nothing is missing")
        t.equal(title(.setup, in: entries(AgentStatus(), finished: false)), "Continue Setup…", "setup is offered until onboarding is finished")
        t.equal(title(.setup, in: entries(AgentStatus(), missing: [.accessibility])), "Turn On Accessibility…", "a missing permission is offered by name")

        // The logs.
        let withLogs = MenuModel.entries(MenuState(display: HUDDisplay(status: AgentStatus()), showsLogs: true))
        t.check(title(.logs, in: off) == nil, "no session logs are offered unless there are some or logging is on")
        t.equal(title(.logs, in: withLogs), "Show Session Logs", "when there are, the menu offers them")
        t.equal(withLogs.last, MenuEntry(kind: .action(.quit), title: "Quit SuperSonic"), "and Quit is still last")
        t.check(!MenuModel.showsLogs(loggingOn: false, folderExists: false), "off and no folder: not offered")
        t.check(MenuModel.showsLogs(loggingOn: true, folderExists: false), "on: offered")
        t.check(MenuModel.showsLogs(loggingOn: false, folderExists: true), "off but logs exist: offered")

        // Quit: last, enabled, in every state.
        var states = AgentPhase.allTestCases.map { entries(AgentStatus(phase: $0)) }
        states.append(entries(AgentStatus(), finished: false))
        for entries in states {
            t.equal(entries.last, MenuEntry(kind: .action(.quit), title: "Quit SuperSonic"), "Quit is always the last entry and enabled")
        }
    }

    static func launchModes(_ t: inout TestLog) {
        t.group("command line")
        t.equal(LaunchMode(arguments: []), .app(scripted: false), "no arguments runs the app")
        t.equal(LaunchMode(arguments: ["--scripted"]), .app(scripted: true), "--scripted")
        t.equal(LaunchMode(arguments: ["-NSDocumentRevisionsDebugMode", "YES"]), .app(scripted: false), "arguments macOS adds are ignored")
        t.equal(LaunchMode(arguments: ["--shot", "hud-off-dark", "--out", "a.png"]), .shot(name: "hud-off-dark", out: "a.png", scale: 2), "--shot with --out")
        t.equal(LaunchMode(arguments: ["--out", "a.png", "--scale", "1", "--shot", "icon"]), .shot(name: "icon", out: "a.png", scale: 1), "any order, with --scale")
        t.equal(LaunchMode(arguments: ["--shot", "list"]), .shot(name: "list", out: nil, scale: 2), "--shot list needs no --out")
        t.equal(LaunchMode(arguments: ["--shot", "icon"]), .invalid("--shot icon needs --out."), "--shot without --out is refused")
        t.equal(LaunchMode(arguments: ["--selftest"]), .selfTest, "--selftest")
        t.equal(LaunchMode(arguments: ["--smoke"]), .smoke(SmokeOptions(seconds: 4)), "--smoke has a default length")
        t.equal(LaunchMode(arguments: ["--smoke", "2.5", "--stuck"]), .smoke(SmokeOptions(seconds: 2.5, stuck: true)), "--smoke with seconds and --stuck")
        t.equal(LaunchMode(arguments: ["--smoke", "--out", "a.png"]), .smoke(SmokeOptions(seconds: 4, picture: "a.png")), "--smoke with a picture")
        t.equal(LaunchMode(arguments: ["--smoke", "--live"]), .smoke(SmokeOptions(seconds: 4, live: true)), "--smoke on the real start-up path")
        t.equal(LaunchMode(arguments: ["--bogus"]), .invalid("Unknown argument --bogus."), "an unknown argument is refused, not ignored")
        var real = SmokeOptions(seconds: 15)
        real.real = true
        t.equal(LaunchMode(arguments: ["--smoke", "--real"]), .smoke(real), "a real run listens for fifteen seconds unless told otherwise")
        real.seconds = 40
        real.typed = ["What is on my screen?", "And now?"]
        real.haltAfter = 2.5
        real.restart = true
        real.muted = true
        real.expect = "42"
        real.picture = "shots/real"
        t.equal(LaunchMode(arguments: ["--smoke", "40", "--real", "--type", "What is on my screen?", "--type", "And now?", "--halt-after", "2.5", "--restart", "--muted", "--expect", "42", "--out", "shots/real"]), .smoke(real), "every option of a real run is read")
        t.equal(LaunchMode(arguments: ["--real"]), .invalid("--real, --type, --halt-after, --restart, --muted, --expect, --no-audio, --hidden and --log go with --smoke."), "--real alone is refused: a real session must be asked for on purpose")
        var quiet = SmokeOptions(seconds: 15)
        quiet.real = true
        quiet.noAudio = true
        quiet.hidden = true
        quiet.logFolder = "build/logs"
        t.equal(LaunchMode(arguments: ["--smoke", "--real", "--no-audio", "--hidden", "--log", "build/logs"]), .smoke(quiet), "a real run can be told to use no sound devices, stay out of sight and keep a log")
        var seen = SmokeOptions(seconds: 4)
        seen.hidden = true
        t.equal(LaunchMode(arguments: ["--smoke", "--hidden"]), .smoke(seen), "any smoke run can stay out of sight")
        t.equal(LaunchMode(arguments: ["--smoke", "--real", "--type", " "]), .invalid("--type needs a request in quotes."), "an empty request is refused")
    }

    static func commandText(_ t: inout TestLog) {
        t.group("commands in a sentence")
        let message = "No sign-in. Run `aws sso login --profile demo` (SSO) or `aws configure --profile demo`, then try again."
        t.equal(CommandText.commands(in: message), ["aws sso login --profile demo", "aws configure --profile demo"], "both commands are found, in order")
        t.equal(CommandText.commands(in: "AWS sign-in found."), [], "a sentence without commands has none")
        t.equal(CommandText.commands(in: "odd ` backtick"), [], "one stray backtick is not a command")
        t.check(!CommandText.plain(message).contains("`"), "the plain form has no backticks")
    }
}

extension AgentPhase {
    /// Every phase, for checks that must hold in all of them. Written out so a new phase breaks the build here.
    static var allTestCases: [AgentPhase] {
        let all: [AgentPhase] = [.off, .connecting, .listening, .hearing, .thinking, .speaking, .acting, .error]
        for phase in all {
            switch phase {
            case .off, .connecting, .listening, .hearing, .thinking, .speaking, .acting, .error: break
            }
        }
        return all
    }
}
