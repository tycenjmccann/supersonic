// A step is done in the app it is for. Seen live: asked to open a terminal and a
// browser and then to go to a folder "in the terminal", the model pressed cmd+n and
// typed the shell command with Safari in front, twice.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct FrontAppTests {
    static let terminal = Screens.make("Terminal", "com.apple.Terminal", "demo — -zsh — 80×24", [
        el(1, "text area", "shell", 100, 150, 900, 550, value: "sam@mac demo % ", focused: true),
    ])

    static let chromeOnX = Screens.make("Google Chrome", "com.google.Chrome", "Home / X - Google Chrome - Sam", [
        el(1, "link", "Home", 110, 180, 120, 24),
        el(2, "text area", "Post text", 300, 180, 560, 120),
        el(3, "button", "Post", 780, 310, 80, 28),
    ])

    /// Safari with the cursor in its address field, as it is right after it opens.
    static let safariOpen = Screens.make("Safari", "com.apple.Safari", "Start Page", [
        el(1, "text field", "Address and Search", 330, 112, 440, 26, focused: true),
    ])

    // MARK: The step goes where it is meant

    @Test func aStepForTheTerminalWithTheBrowserInFrontBringsTheTerminalForwardFirst() async {
        let rig = ToolRig(Self.safariOpen)
        rig.mac.after("open app Terminal", show: Self.terminal)
        let result = await rig.run("type", ["text": "cd ~/Desktop/demo", "submit": true, "app": "Terminal"])
        #expect(result.ok)
        // Nothing went into Safari's address field: the first thing done was to bring Terminal forward.
        #expect(rig.mac.actions == ["open app Terminal", "type cd ~/Desktop/demo", "key return"])
        #expect(rig.mac.screen.app == "Terminal" && rig.mac.screen.elements[0].value.hasSuffix("cd ~/Desktop/demo"))
        #expect(result.text("did") == "Brought <<<Terminal>>> to the front first. Typed the text into the text area <<<shell>>> and pressed Return.")
        #expect(result.text("app") == "<<<Terminal>>>")
    }

    @Test func aShortcutForTheTerminalDoesNotGoToTheBrowser() async {
        let rig = ToolRig(Self.safariOpen)
        rig.mac.after("open app Terminal", show: Self.terminal)
        let result = await rig.run("press", ["keys": "cmd+n", "app": "the terminal"])
        #expect(result.ok && rig.mac.actions == ["open app Terminal", "key cmd+n"])
    }

    @Test func withTheAppAlreadyInFrontNothingIsOpened() async {
        for said in ["Terminal", "the terminal", "<<<Terminal>>>", "terminal app", ""] {
            let rig = ToolRig(Self.terminal)
            let result = await rig.run("type", ["text": "ls", "submit": true, "app": .string(said)])
            #expect(result.ok && rig.mac.actions == ["type ls", "key return"], "\(said): \(rig.mac.actions)")
            #expect(!result.text("did").contains("Brought"), "\(said)")
        }
    }

    @Test func withNoAppNamedTheStepIsForTheAppInFront() async {
        let rig = ToolRig(Self.safariOpen)
        let result = await rig.run("type", ["text": "weather in Denver", "submit": true])
        #expect(result.ok && rig.mac.actions == ["type weather in Denver", "key return"])
    }

    @Test func ifTheAppDoesNotComeToTheFrontNothingIsDone() async {
        // The app is asked for and Safari stays in front (a dialog holds it, the app is slow to start).
        let rig = ToolRig(Self.safariOpen)
        let result = await rig.run("type", ["text": "cd ~/Desktop/demo", "submit": true, "app": "Terminal"])
        #expect(!result.ok)
        #expect(result.text("error") == "Terminal did not come to the front, so nothing was done. <<<Safari>>> is in front. The window is <<<Start Page>>>.")
        #expect(rig.mac.actions == ["open app Terminal"])
        #expect(rig.mac.screen.elements[0].value.isEmpty)
    }

    @Test func anAppWhoseWindowGoesByALongerNameHasStillCome() async {
        let rig = ToolRig(Self.safariOpen)
        rig.mac.after("open app iTerm", show: Screens.make("iTerm2", "com.googlecode.iterm2", "zsh", [
            el(1, "text area", "shell", 100, 150, 900, 550, value: "% ", focused: true),
        ]))
        let result = await rig.run("type", ["text": "ls", "submit": true, "app": "iTerm"])
        #expect(result.ok && rig.mac.actions == ["open app iTerm", "type ls", "key return"])
    }

    @Test func anAppThatIsNotThereIsSaidAndNothingIsDone() async {
        let rig = ToolRig(Self.safariOpen)
        rig.mac.fail("open app Blender", "There is no app called Blender on this Mac.")
        let result = await rig.run("press", ["keys": "cmd+n", "app": "Blender"])
        #expect(!result.ok)
        #expect(result.text("error") == "There is no app called Blender on this Mac. Nothing was done. <<<Safari>>> is in front. The window is <<<Start Page>>>.")
        #expect(!rig.mac.actions.contains("key cmd+n"))
    }

    @Test func theUsersHandsOnTheMacHoldTheSwitchBackToo() async {
        let rig = ToolRig(Self.safariOpen)
        rig.mac.after("open app Terminal", show: Self.terminal)
        rig.gate.userActive()
        rig.clock.whenSleeping { rig.gate.userActive() }
        let result = await rig.run("type", ["text": "ls", "submit": true, "app": "Terminal"])
        #expect(result["paused"] != nil && rig.mac.actions.isEmpty)
    }

    @Test func seeReadsTheAppThatWasNamed() async {
        let rig = ToolRig(Self.chromeOnX)
        rig.mac.after("open app Terminal", show: Self.terminal)
        let result = await rig.run("see", ["app": "Terminal"])
        #expect(result.text("front") == "<<<Terminal>>> is in front. The window is <<<demo — -zsh — 80×24>>>.")
        #expect(result.text("first") == "Brought <<<Terminal>>> to the front first.")
        #expect(result.text("things").contains("text area shell"))
    }

    @Test func claudeCodeIsInTheTerminalNotAnAppOfThatName() async {
        // There is a Claude app on this Mac. "Claude Code" must not open it.
        let rig = ToolRig(Self.chromeOnX)
        rig.mac.after("open app Terminal", show: Self.terminal)
        let result = await rig.run("type", ["text": "Build a hello world page.", "submit": true, "app": "Claude Code"])
        #expect(result.ok && rig.mac.actions.first == "open app Terminal")
        #expect(!rig.mac.actions.contains { $0.hasPrefix("open app Claude") })
    }

    @Test func aPageIsFoundByItsSiteInTheBrowserThatShowedIt() async {
        let rig = ToolRig(Self.chromeOnX)
        _ = await rig.run("see")  // the model works on the X page,
        rig.mac.screen = Self.terminal  // then in Terminal,
        await rig.runner.screenChanged()
        _ = await rig.run("see")
        rig.mac.after("open app Google Chrome", show: Self.chromeOnX)
        // and then goes back to the post.
        let result = await rig.run("type", ["text": "Announcing SuperSonic!", "into": "post text", "app": "x.com"])
        #expect(result.ok)
        #expect(rig.mac.actions == ["open app Google Chrome", "focus e2 Post text", "type Announcing SuperSonic!"])
        #expect(result.text("app") == "<<<Google Chrome>>>")
    }

    // MARK: Every result says where it happened

    @Test func everyActionsResultNamesTheAppItHappenedIn() async {
        let rig = ToolRig(Self.safariOpen)
        // The mistake seen live, as the model now reads it: the shell command went to Safari.
        let typed = await rig.run("type", ["text": "cd ~/Desktop/demo", "submit": true])
        #expect(typed.text("app") == "<<<Safari>>>")
        #expect((await rig.run("press", ["keys": "tab"])).text("app") == "<<<Safari>>>")
        #expect((await rig.run("scroll", ["direction": "down"])).text("app") == "<<<Safari>>>")
        // Also when more steps wait behind it and the news is held back.
        let queued = await rig.runner.run(call("press", ["keys": "escape"]), CallContext(batch: 9, index: 0, size: 2, moreQueued: true))
        #expect(queued.text("app") == "<<<Safari>>>" && queued["new"] == nil)
    }

    @Test func whatCannotBeFoundSaysWhichAppWasSearched() async {
        // Seen live: the user had moved to Messages by hand. The model, still thinking of Notes,
        // asked for the note, was told only that nothing matched, and went back to Notes.
        let rig = ToolRig(Screens.messages)
        let result = await rig.run("type", ["text": "On my way", "into": "Note"])
        #expect(!result.ok && result.text("app") == "<<<Messages>>>")
        #expect(rig.mac.actions.allSatisfy { $0.hasPrefix("screenshot") })
    }

    // MARK: A step sent again

    @Test func aStepSentAgainIsKnownEvenWithAnotherAppNowInFront() async {
        // Seen live: type into the post, open Terminal, run a command; and while those ran, the
        // same three again. The first of the repeats arrived with Terminal in front, where
        // there is no post: it was searched for with a picture and came back as an error.
        let rig = ToolRig(Self.chromeOnX)
        rig.mac.after("open app Terminal", show: Self.terminal)
        let plan: [ToolCall] = [
            call("type", ["text": "Announcing SuperSonic!", "into": "Post text"]),
            call("open", ["name": "Terminal"]),
            call("type", ["text": "ls", "submit": true]),
        ]
        for (index, step) in plan.enumerated() {
            #expect((await rig.runner.run(step, CallContext(batch: 1, index: index, size: 3, moreQueued: index < 2))).ok)
        }
        let done = rig.mac.actions
        #expect(done == ["focus e2 Post text", "type Announcing SuperSonic!", "open app Terminal", "type ls", "key return"])
        // The same plan again, sent before the model had seen those results; this time it also says where.
        let again: [ToolCall] = [
            call("type", ["text": "Announcing SuperSonic!", "into": "Post text", "app": "x.com"]),
            call("open", ["name": "Terminal"]),
            call("type", ["text": "ls", "submit": true, "app": "Terminal"]),
        ]
        for (index, step) in again.enumerated() {
            let result = await rig.runner.run(step, CallContext(batch: 2, index: index, size: 3, stale: true, moreQueued: index < 2))
            #expect(result == ["ok": true, "did": "That step was already done, so it was not done again."], "step \(index + 1): \(result.json)")
        }
        // Nothing more was done, nothing was looked for in a picture, and Terminal is still in front.
        #expect(rig.mac.actions == done)
        #expect(rig.sight.questions.isEmpty)
        #expect(rig.mac.screen.app == "Terminal")
    }

    @Test func aNewStepAfterTheRepeatsStillRuns() async {
        let rig = ToolRig(Self.terminal)
        #expect((await rig.runner.run(call("type", ["text": "ls", "submit": true]), CallContext(batch: 1))).ok)
        let repeated = await rig.runner.run(call("type", ["text": "ls", "submit": true, "app": "Terminal"]), CallContext(batch: 2, index: 0, size: 2, stale: true, moreQueued: true))
        #expect(repeated.text("did") == "That step was already done, so it was not done again.")
        let new = await rig.runner.run(call("type", ["text": "pwd", "submit": true, "app": "Terminal"]), CallContext(batch: 2, index: 1, size: 2, stale: true))
        #expect(new.text("did").hasPrefix("Typed the text"))
        #expect(rig.mac.actions == ["type ls", "key return", "type pwd", "key return"])
    }

    // MARK: Which app the words mean

    @Test func theWordsAreMatchedToTheAppInFrontAndTheWindowsReadSoFar() {
        typealias Seen = ToolRunner.SeenWindow
        let chrome = Seen(app: "Google Chrome", bundleID: "com.google.Chrome", title: "Home / X - Google Chrome - Sam")
        let iterm = Seen(app: "iTerm2", bundleID: "com.googlecode.iterm2", title: "zsh")
        let xcode = Screens.make("Xcode", "com.apple.dt.Xcode", "SuperSonic — Package.swift", [])
        let friday = Screens.make("TextEdit", "com.apple.TextEdit", "Notes for Friday", [])
        func which(_ said: String, _ front: ScreenSnapshot, _ seen: [Seen] = []) -> ToolRunner.Which {
            ToolRunner.whichApp(said, front: front, seen: seen)
        }
        // The app in front, however it is said.
        #expect(which("Chrome", Self.chromeOnX) == .front)
        #expect(which("the Terminal app", Self.terminal) == .front)
        #expect(which("  ", Self.terminal) == .front)
        // Another app: by the name it was seen under, or as said when it has not been used yet.
        #expect(which("chrome", Self.terminal, [chrome]) == .open("Google Chrome"))
        #expect(which("Safari", Self.terminal, [chrome]) == .open("Safari"))
        // Whole words: X is not Xcode.
        #expect(which("X", xcode) == .open("X"))
        // "The browser" is the one in front, or the one used last; never a guess.
        #expect(which("the browser", Self.chromeOnX) == .front)
        #expect(which("web browser", Self.terminal, [chrome]) == .open("Google Chrome"))
        #expect(which("browser", Self.terminal) == .unknown("No browser has been opened yet."))
        // A page goes by its site: the browser showing it, in front or not.
        #expect(which("x.com", Self.chromeOnX) == .front)
        #expect(which("the X post", Self.chromeOnX) == .front)
        #expect(which("https://www.x.com/home", Self.terminal, [chrome]) == .open("Google Chrome"))
        #expect(which("x.com", Self.terminal) == .unknown("No window read so far shows x.com."))
        // Only a browser's window is known by its title: a document called "Notes for Friday" is not the Notes app.
        #expect(which("Notes", friday) == .open("Notes"))
        // Claude Code and the shell are a terminal: the one in front, the one used, or Terminal.
        #expect(which("Claude Code", Self.terminal) == .front)
        #expect(which("cloud code", Self.chromeOnX, [chrome, iterm]) == .open("iTerm2"))
        #expect(which("the shell", Self.chromeOnX, [chrome]) == .open("Terminal"))
    }
}
