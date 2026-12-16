// A terminal is one long text area. Seen live: a program in it asked a question
// a second after Return, the result had been read before that, and the voice
// model typed the same request three more times at a question it could not see.
import CoreGraphics
import Foundation
import Testing
import SuperSonicTypes
@testable import SuperSonicCore

private enum Shell {
    static let menu = el(7, "menu", "Shell", 80, 0, 50, 24, press: true)
    static func screen(_ text: String, _ more: [ScreenElement] = []) -> ScreenSnapshot {
        Screens.make("Terminal", "com.example.terminal", "demo", [el(1, "text area", "shell", 100, 150, 900, 550, value: text, focused: true)] + more)
    }
    static let prompt = screen("demo %")
    static let asking = screen("demo % tool\nUse the paid plan?\n❯ Yes\n  No")
}

@Suite struct TerminalTests {
    @Test func anAnswerThatComesAMomentAfterReturnIsInTheResult() async {
        let rig = ToolRig(Shell.prompt)
        rig.mac.after("key return", show: Shell.asking, afterSnapshots: 3)
        let result = await rig.run("type", ["text": "tool", "submit": true])
        #expect(result.text("new").contains("Use the paid plan?"))
    }

    @Test func returnPressedOnItsOwnWaitsTheSameWay() async {
        let rig = ToolRig(Shell.prompt)
        rig.mac.after("key return", show: Shell.asking, afterSnapshots: 4)
        let result = await rig.run("press", ["keys": "return"])
        #expect(result.text("new").contains("Use the paid plan?"))
    }

    @Test func aOneLineFieldIsNotWaitedOn() async {
        // The wait is for terminals. A search field answers at once, and the user is waiting.
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("type", ["text": "Jev", "into": "search field", "submit": true])
        let field = rig.mac.snapshots
        let shell = ToolRig(Shell.prompt)
        _ = await shell.run("type", ["text": "ls", "submit": true])
        #expect(field <= 4 && shell.mac.snapshots >= field + 3)
    }

    @Test func aScreenThatNeverHoldsStillIsGivenUpOn() async {
        // A spinner redraws for ever. The look is bounded, not the wait.
        let rig = ToolRig(Shell.prompt)
        rig.mac.neverStill()
        let result = await rig.run("type", ["text": "tool", "submit": true])
        #expect(result["ok"]?.bool == true && rig.mac.snapshots <= 12)
    }

    @Test func aCopiedEntryWhoseHandleNowMeansSomethingElseGoesByItsWords() async {
        // The model was shown e1 as the terminal's text. A menu opened and e1 became its
        // first item. "e1 text area shell" must not press the menu item.
        let open = Shell.screen("demo %", [el(1, "menu item", "New Window", 80, 30, 200, 24)])
        let menuOpen = ScreenSnapshot(app: open.app, bundleID: open.bundleID, pid: open.pid, windowTitle: open.windowTitle, windowFrame: open.windowFrame,
                                      elements: [open.elements[1], el(9, "text area", "shell", 100, 150, 900, 550, value: "demo %", focused: true)])
        let rig = ToolRig(menuOpen)
        _ = await rig.run("see")
        _ = await rig.run("click", ["target": "e1 text area shell"])
        #expect(!rig.mac.actions.contains { $0.contains("New Window") })
    }

    @Test func aHandleThatStillMeansTheSameThingIsUsed() {
        #expect(ToolRunner.agrees(el(4, "link", "Jev Okafor", 0, 0, 10, 10), with: "link Jev Okafor result 2"))
        #expect(ToolRunner.agrees(el(4, "text area", "", 0, 0, 10, 10), with: "text area, empty"))
        #expect(!ToolRunner.agrees(el(1, "menu item", "New Window", 0, 0, 10, 10), with: "text area shell"))
    }

    @Test func theNewestLinesOfATerminalSurviveATightBudget() {
        // The screen reader hands over the end of what the terminal shows, "…" in front.
        let lines = (1...60).map { "line \($0) of the output" }.joined(separator: " ")
        let cut = ScreenWords.content("…" + lines, limit: 120)
        #expect(cut.hasPrefix("…") && cut.hasSuffix("line 60 of the output") && cut.count <= 120)
        // Anything else is cut at its end, as before.
        let plain = ScreenWords.content(lines, limit: 120)
        #expect(plain.hasPrefix("line 1 of the output") && plain.hasSuffix("..."))
    }
}

/// A question a program asks in the terminal is the user's to answer.
@Suite struct TerminalQuestionTests {
    static let list = "demo % tool\nUse the paid plan?\n❯ Yes, switch\n  No, stay\nenter to confirm · esc to cancel"
    static let asking = Shell.screen(list)
    static let yesNo = Shell.screen("demo % install\nThis will add 14 packages. Proceed? (y/n)")

    @Test func theResultThatRevealsAQuestionSaysItIsTheUsers() async {
        let rig = ToolRig(Shell.prompt)
        rig.mac.after("key return", show: Self.asking)
        let result = await rig.run("type", ["text": "tool", "submit": true])
        #expect(result["ok"]?.bool == true)
        #expect(result.text("ask").contains("Use the paid plan?") && result.text("ask").contains("wait for their answer"))
    }

    @Test func nothingGoesToTheTerminalUntilTheUserHasAnswered() async {
        let rig = ToolRig(Shell.prompt)
        rig.mac.after("key return", show: Self.asking)
        _ = await rig.run("type", ["text": "tool", "submit": true])
        let sent = rig.mac.actions.count
        // Seen live: Return, pressed by the model in the same breath, took the first choice.
        for keys in ["return", "down", "escape"] {
            let pressed = await rig.run("press", ["keys": .string(keys)])
            #expect(pressed["ok"]?.bool == false && pressed.text("ask").contains("Use the paid plan?"))
        }
        let typed = await rig.run("type", ["text": "yes", "submit": true])
        #expect(typed["ok"]?.bool == false && rig.mac.actions.count == sent)
    }

    @Test func inAListOnlyEscapeIsAKeyOfItsOwn() async {
        // Seen live: told "continue with the second one", the model pressed Return, and the first was taken.
        let rig = ToolRig(Shell.prompt)
        rig.mac.after("key return", show: Self.asking)
        _ = await rig.run("type", ["text": "tool", "submit": true])
        rig.gate.userSpoke("no, stay")
        let sent = rig.mac.actions.count
        for keys in ["return", "down", "up, return"] {
            #expect((await rig.run("press", ["keys": .string(keys)])).text("error").contains("Call click with the user's choice"))
        }
        #expect(rig.mac.actions.count == sent)
        #expect((await rig.run("press", ["keys": "escape"]))["ok"]?.bool == true && rig.mac.actions.last == "key escape")
    }

    @Test func aYesOrNoPromptTakesKeysOnceTheUserHasAnswered() async {
        let rig = ToolRig(Self.yesNo)
        _ = await rig.run("see")
        rig.gate.userSpoke("just press return")
        #expect((await rig.run("press", ["keys": "return"]))["ok"]?.bool == true && rig.mac.actions.last == "key return")
    }

    @Test func aListIsNotAnsweredWithText() async {
        let rig = ToolRig(Self.asking)
        _ = await rig.run("see")
        rig.gate.userSpoke("switch")
        let typed = await rig.run("type", ["text": "Switch", "submit": true])
        #expect(typed.text("error").contains("call click with the user's choice") && rig.mac.actions.isEmpty)
    }

    @Test func yesOrNoIsAnsweredByTyping() async {
        let rig = ToolRig(Self.yesNo)
        #expect((await rig.run("see")).text("ask").contains("yes or no"))
        rig.gate.userSpoke("yes go ahead")
        #expect((await rig.run("type", ["text": "y", "submit": true]))["ok"]?.bool == true)
        #expect(rig.mac.actions.contains("key return"))
    }

    @Test func aQuestionTheModelWasNeverToldIsToldBeforeAnythingIsSent() async {
        // It came up while the program worked. The user asks for more; Return would take the first choice.
        let rig = ToolRig(Self.asking)
        let typed = await rig.run("type", ["text": "Also add a footer.", "submit": true])
        #expect(typed["ok"]?.bool == false && typed.text("ask").contains("Use the paid plan?") && rig.mac.actions.isEmpty)
    }

    @Test func aNewQuestionAfterAnAnswerWaitsForTheUserAgain() async {
        let rig = ToolRig(Self.asking)
        _ = await rig.run("see")
        rig.gate.userSpoke("yes, switch")
        rig.mac.after("key return", show: Self.yesNo)
        #expect((await rig.run("click", ["target": "Yes, switch"])).text("ask").contains("Proceed?"))
        #expect((await rig.run("type", ["text": "y", "submit": true]))["ok"]?.bool == false)
    }

    @Test func oneAnswerForEachTimeTheUserSpeaks() async {
        // The answer is given; another question comes up at once. The model may not answer that one too.
        let another = Shell.screen("demo % install\nAlso remove the old copy? (y/n)")
        let typed = ToolRig(Self.yesNo)
        _ = await typed.run("see")
        typed.gate.userSpoke("yes")
        typed.mac.after("key return", show: another)
        #expect((await typed.run("type", ["text": "y", "submit": true])).text("ask").contains("Also remove the old copy?"))
        let before = typed.mac.actions.count
        #expect((await typed.run("type", ["text": "y", "submit": true]))["ok"]?.bool == false && typed.mac.actions.count == before)

        let pressed = ToolRig(Self.yesNo)
        _ = await pressed.run("see")
        pressed.gate.userSpoke("just press return")
        pressed.mac.after("key return", show: another)
        #expect((await pressed.run("press", ["keys": "return"])).text("ask").contains("Also remove the old copy?"))
        let sent = pressed.mac.actions.count
        #expect((await pressed.run("press", ["keys": "return"]))["ok"]?.bool == false && pressed.mac.actions.count == sent)
    }

    @Test func whatIsAndIsNotAQuestion() {
        #expect(TerminalQuestion.find(in: Self.asking)?.kind == .list)
        #expect(TerminalQuestion.find(in: Self.yesNo)?.kind == .yesNo)
        #expect(TerminalQuestion.find(in: Shell.screen("Proceed? [Y/n] "))?.kind == .yesNo)
        #expect(TerminalQuestion.find(in: Shell.prompt) == nil)
        // Answered already: the prompt is back below it.
        #expect(TerminalQuestion.find(in: Shell.screen("Proceed? (y/n) y\ndemo %")) == nil)
        #expect(TerminalQuestion.find(in: Shell.screen("Proceed? (y/n) y\nDone. Added 14 packages and audited them all.\ndemo %")) == nil)
        // The same words in a document are not a terminal's question, and neither is a field without the cursor.
        #expect(TerminalQuestion.find(in: Screens.make("Notes", "com.example.notes", "Notes", [el(1, "text field", "Title", 0, 0, 100, 20, value: "enter to confirm", focused: true)])) == nil)
        #expect(TerminalQuestion.find(in: Screens.make("Terminal", "com.example.terminal", "demo", [el(1, "text area", "shell", 0, 0, 100, 100, value: Self.list)])) == nil)
    }
}

/// A pretend program showing a list: the arrow keys move the mark among the choices, Return takes the marked one.
private final class ListProgram: @unchecked Sendable {
    private let lock = NSLock()
    private let question: String
    private let choices: [(name: String, more: String)]
    private var marked = 0
    private var deaf = false
    init(_ question: String, _ choices: [(String, String)], marked: Int = 0, deaf: Bool = false) {
        self.marked = marked
        self.question = question
        self.choices = choices.map { (name: $0.0, more: $0.1) }
        self.deaf = deaf
    }
    var screen: ScreenSnapshot {
        let (marked, lines) = lock.withLock { (self.marked, choices) }
        let list = lines.enumerated().map { index, choice in
            (index == marked ? "❯ " : "") + choice.name + (choice.more.isEmpty ? "" : "\n" + choice.more)
        }.joined(separator: "\n")
        return Shell.screen("demo % tool\n\(question)\n\(list)\nenter to confirm · esc to cancel")
    }
    func attach(to mac: FakeMac) {
        mac.onKey { [self] key, _ in press(key) }
    }

    private func press(_ key: String) -> ScreenSnapshot? {
        let chosen: String? = lock.withLock {
            guard !deaf else { return nil }
            switch key {
            case "down": marked = min(marked + 1, choices.count - 1)
            case "up": marked = max(marked - 1, 0)
            case "return": return choices[marked].name
            default: break
            }
            return nil
        }
        if let chosen { return Shell.screen("demo % tool\nChosen: \(chosen)\nWorking") }
        return key == "down" || key == "up" ? screen : nil
    }
}

@Suite struct TerminalChoiceTests {
    private func rig(_ program: ListProgram, said: String?) async -> ToolRig {
        let rig = ToolRig(program.screen)
        program.attach(to: rig.mac)
        _ = await rig.run("see")
        if let said { rig.gate.userSpoke(said) }
        return rig
    }

    private func keys(_ rig: ToolRig) -> [String] { rig.mac.actions.filter { $0.hasPrefix("key ") } }

    private static let plans = [("Switch to Opus and continue", ""), ("Continue with Fable", "")]
    private static let numbered = [("1. Yes", ""), ("2. Yes, and do not ask again", ""), ("3. No", "")]

    @Test func theUsersChoiceIsReachedWithTheArrowsAndConfirmed() async {
        let rig = await rig(ListProgram("Which plan?", Self.plans), said: "continue with fable")
        let result = await rig.run("click", ["target": "Continue with Fable"])
        #expect(keys(rig) == ["key down", "key return"])
        #expect(result.text("did").contains("Continue with Fable") && rig.mac.screen.elements[0].value.contains("Chosen: Continue with Fable"))
    }

    @Test func theMarkedChoiceNeedsOnlyReturn() async {
        let rig = await rig(ListProgram("Which plan?", Self.plans), said: "switch to opus")
        _ = await rig.run("click", ["target": "switch to Opus"])
        #expect(keys(rig) == ["key return"] && rig.mac.screen.elements[0].value.contains("Chosen: Switch to Opus"))
    }

    @Test func aChoiceAboveTheMarkIsReachedGoingUp() async {
        let rig = await rig(ListProgram("Which plan?", Self.plans, marked: 1), said: "switch to opus")
        _ = await rig.run("click", ["target": "Switch to Opus"])
        #expect(keys(rig) == ["key up", "key return"] && rig.mac.screen.elements[0].value.contains("Chosen: Switch to Opus"))
    }

    @Test func numberedChoicesGoByWhatTheySay() async {
        let no = await rig(ListProgram("Run it?", Self.numbered), said: "no")
        _ = await no.run("click", ["target": "No"])
        #expect(keys(no) == ["key down", "key down", "key return"] && no.mac.screen.elements[0].value.contains("Chosen: 3. No"))
        // "Yes" is in two of the lines: the one that says only that is meant.
        let yes = await rig(ListProgram("Run it?", Self.numbered), said: "yes")
        _ = await yes.run("click", ["target": "yes"])
        #expect(keys(yes) == ["key return"] && yes.mac.screen.elements[0].value.contains("Chosen: 1. Yes"))
    }

    @Test func aChoiceWithALineOfExplanationUnderItIsStillReached() async {
        // Counting lines would press down twice and overshoot. The mark is looked at after every press.
        let program = ListProgram("Run it?", [("Yes", "runs the command now"), ("No", "leaves everything as it is"), ("Always", "and never asks again")])
        let rig = await rig(program, said: "no")
        _ = await rig.run("click", ["target": "No"])
        #expect(keys(rig) == ["key down", "key return"] && rig.mac.screen.elements[0].value.contains("Chosen: No"))
    }

    @Test func nothingIsChosenBeforeTheUserAnswers() async {
        let rig = await rig(ListProgram("Which plan?", Self.plans), said: nil)
        let result = await rig.run("click", ["target": "Switch to Opus"])
        #expect(result.text("ask").contains("Which plan?") && keys(rig).isEmpty)
    }

    @Test func wordsThatNameNoChoiceChooseNothing() async {
        let rig = await rig(ListProgram("Which plan?", Self.plans), said: "the cheap one")
        let result = await rig.run("click", ["target": "the cheap one"])
        #expect(result.text("ask").contains("does not name one of the choices") && keys(rig).isEmpty)
    }

    @Test func returnIsNotPressedUnlessTheMarkIsSeenOnTheChoice() async {
        // A program that does not answer the arrow keys: Return would take the wrong choice.
        let rig = await rig(ListProgram("Which plan?", Self.plans, deaf: true), said: "continue with fable")
        let result = await rig.run("click", ["target": "Continue with Fable"])
        #expect(result["ok"]?.bool == false && !keys(rig).contains("key return"))
    }

    @Test func aQuestionWithARunningClockInItIsAnsweredOnceTheUserHasSpoken() async {
        // Seen live: "blocks this request in 1:26" changed every second, every read looked
        // like a new question, and the user's yes was refused until the question had gone.
        let program = ListProgram("Run it? This request is blocked in 1:30", Self.numbered)
        let rig = ToolRig(program.screen)
        program.attach(to: rig.mac)
        rig.mac.eachSnapshot { screen, reads in
            let elements = screen.elements.map { e in
                ScreenElement(id: e.id, role: e.role, label: e.label, value: e.value.replacingOccurrences(of: "1:30", with: "1:\(max(10, 30 - reads))"),
                              frame: e.frame, enabled: e.enabled, focused: e.focused, canPress: e.canPress, canType: e.canType)
            }
            return ScreenSnapshot(app: screen.app, bundleID: screen.bundleID, pid: screen.pid, windowTitle: screen.windowTitle,
                                  windowFrame: screen.windowFrame, elements: elements, takenAt: screen.takenAt)
        }
        #expect((await rig.run("see")).text("ask").contains("Run it?"))
        rig.gate.userSpoke("yes")
        // The model often reads the screen once more before it acts: that is not a new question either.
        _ = await rig.run("see")
        _ = await rig.run("click", ["target": "yes"])
        #expect(keys(rig) == ["key return"] && rig.mac.screen.elements[0].value.contains("Chosen: 1. Yes"))
    }

    @Test func readingTheListOffTheScreen() {
        let text = "Which plan?\nSwitch to Opus and continue\n❯ 2. Continue with Fable\nenter to confirm · esc to cancel\nsome status line"
        let list = TerminalQuestion.choices(in: text)
        #expect(list?.lines == ["Which plan?", "Switch to Opus and continue", "Continue with Fable"] && list?.marked == 2)
        #expect(TerminalQuestion.choices(in: "Which plan?\nOpus\nFable\nenter to confirm") == nil)
        #expect(TerminalQuestion.line(for: "the Fable one", in: ["Which plan?", "Switch to Opus and continue", "Continue with Fable"]) == 2)
        #expect(TerminalQuestion.line(for: "something else", in: ["Switch to Opus and continue", "Continue with Fable"]) == nil)
    }
}
