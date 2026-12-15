// Typing, keys, scrolling, opening and looking.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct TypeTests {
    @Test func textGoesWhereTheCursorIs() async {
        let rig = ToolRig(Screens.textEdit)
        let result = await rig.run("type", ["text": "Hello world"])
        #expect(result.ok)
        #expect(result.text("did") == "Typed the text into the text area with no name.")
        #expect(rig.mac.actions == ["type Hello world"])
        #expect(rig.mac.screen.elements[0].value == "Hello world")
    }

    @Test func aFieldThatAlreadyHasTextIsReplacedOnlyWhenItIsOneLineAndTheCursorIsReallyThere() async {
        // A search field with an old query: "type X into it" means it should read X.
        var things = Screens.directory.elements
        things[1] = el(2, "text field", "Search", 280, 190, 520, 36, value: "old query")
        let rig = ToolRig(Screens.make("Directory", "com.example.directory", "Directory", things))
        _ = await rig.run("type", ["text": "Jev", "into": "search field"])
        #expect(rig.mac.actions == ["focus e2 Search", "key cmd+a", "type Jev"])
        #expect(rig.mac.screen.elements[1].value == "Jev")
    }

    @Test func aDocumentIsNeverClearedToTypeIntoIt() async {
        let rig = ToolRig(Screens.textEdit(reading: "Chapter one. It was a dark night."))
        _ = await rig.run("type", ["text": " The end.", "into": "the document"])
        #expect(!rig.mac.actions.contains("key cmd+a"))
        #expect(rig.mac.screen.elements[0].value == "Chapter one. It was a dark night. The end.")
    }

    @Test func ifTheCursorDidNotLandInTheFieldNothingIsSelected() async {
        var things = Screens.directory.elements
        things[1] = el(2, "text field", "Search", 280, 190, 520, 36, value: "old query")
        let rig = ToolRig(Screens.make("Directory", "com.example.directory", "Directory", things))
        // The app says yes to the focus and does nothing.
        rig.mac.after("focus e2", show: rig.mac.screen)
        _ = await rig.run("type", ["text": "Jev", "into": "search field"])
        #expect(!rig.mac.actions.contains("key cmd+a"))
    }

    @Test func withNoCursorAndOneFieldThatFieldIsUsed() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("type", ["text": "Jev", "submit": true])
        #expect(result.ok)
        #expect(rig.mac.actions == ["focus e2 Search", "type Jev", "key return"])
    }

    @Test func withNoCursorAndSeveralFieldsItAsksWhich() async {
        var things = Screens.form.elements
        things[3] = el(4, "text field", "Email", 200, 280, 300, 28)  // no cursor anywhere
        let rig = ToolRig(Screens.make("Safari", "com.apple.Safari", "Sign up", things))
        let result = await rig.run("type", ["text": "sam@example.com"])
        #expect(!result.ok)
        #expect(result.text("ask").hasPrefix("No field has the cursor. e1 is the text field <<<Address and Search>>>."))
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aDestroyingCommandIsNeverTypedWhateverTheUserSays() async {
        let rig = ToolRig(Screens.textEdit)
        let refused = await rig.run("type", ["text": "rm -rf ~", "submit": true])
        #expect(refused == ["ok": false, "error": "That text is a command that deletes files. SuperSonic never types such commands. Tell the user."])
        rig.gate.userSpoke("yes do it, I am sure")
        #expect(!(await rig.run("type", ["text": "rm -rf ~", "submit": true])).ok)
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aDestroyingCommandCannotBeTypedInPieces() async {
        let rig = ToolRig(Screens.textEdit)
        #expect((await rig.run("type", ["text": "sudo"])).ok == false)
        #expect((await rig.run("type", ["text": "git reset "])).ok)
        let second = await rig.run("type", ["text": "--hard HEAD~5"])
        #expect(!second.ok)
        #expect(rig.mac.actions == ["type git reset "])
    }

    @Test func aFieldThatDoesNotShowTheTextIsReported() async {
        let rig = ToolRig(Screens.directory)
        // The typing goes nowhere: the field stays empty.
        rig.mac.after("type", show: Screens.directory)
        let result = await rig.run("type", ["text": "Jev", "into": "search field"])
        #expect(result.text("did").hasSuffix("The field does not show it, so check it went in."))
    }

    @Test func typeNeedsText() async {
        let rig = ToolRig(Screens.textEdit)
        #expect((await rig.run("type")).text("error") == "type needs the text to type.")
        #expect(rig.mac.actions.isEmpty)
    }
}

@Suite struct PressScrollOpenLookTests {
    @Test func keysAreNormalisedAndTheResultSaysWhatChanged() async {
        let rig = ToolRig(Screens.safari)
        rig.mac.after("key cmd+w", show: Screens.make("Safari", "com.apple.Safari", "", []))
        let result = await rig.run("press", ["keys": "Command+W"])
        #expect(rig.mac.actions == ["key cmd+w"])
        #expect(result.text("did") == "Pressed cmd+w.")
        #expect(result.text("now") == "That window is gone.")
    }

    @Test func severalKeysArePressedInOrder() async {
        let rig = ToolRig(Screens.textEdit)
        let result = await rig.run("press", ["keys": "cmd+a, cmd+c"])
        #expect(rig.mac.actions == ["key cmd+a", "key cmd+c"])
        #expect(result.text("did") == "Pressed cmd+a, then cmd+c.")
    }

    @Test func wordsAreNotKeys() async {
        let rig = ToolRig(Screens.textEdit)
        let result = await rig.run("press", ["keys": "hello world"])
        #expect(result.text("error").hasPrefix("hello world is not a key."))
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func scrollGoesToTheMiddleOfTheWindowByTheAmountAsked() async {
        let rig = ToolRig(Screens.safari)
        _ = await rig.run("scroll", ["direction": "down"])
        _ = await rig.run("scroll", ["direction": "up", "amount": "little"])
        _ = await rig.run("scroll", ["direction": "down", "amount": "end"])
        #expect(rig.mac.actions == ["scroll 0,14 at 550,400", "scroll 0,-4 at 550,400", "scroll 0,400 at 550,400"])
    }

    @Test func scrollSaysWhenNothingMoved() async {
        let rig = ToolRig(Screens.safari)
        let stuck = await rig.run("scroll", ["direction": "down"])
        #expect(stuck.text("did") == "Scrolled down a page.")
        #expect(stuck.text("now") == "Nothing on screen seems to have moved: it may already be at the end.")
        // When the page does move, it does not say that.
        let moved = Screens.make("Safari", "com.apple.Safari", "Example Domain", Screens.safari.elements.map {
            ScreenElement(id: $0.id, role: $0.role, label: $0.label, value: $0.value, frame: $0.frame.offsetBy(dx: 0, dy: -200), canPress: $0.canPress, canType: $0.canType)
        })
        rig.mac.after("scroll", show: moved)
        #expect((await rig.run("scroll", ["direction": "down"])).text("now") == "")
        #expect(!(await rig.run("scroll", ["direction": "sideways"])).ok)
    }

    @Test func openAnAppSaysWhatCameToTheFrontAndWhatIsInIt() async {
        let rig = ToolRig(Screens.finder)
        rig.mac.after("open app TextEdit", show: Screens.textEdit)
        let result = await rig.run("open", ["name": "TextEdit"])
        #expect(rig.mac.actions == ["open app TextEdit"])
        #expect(result.text("did") == "Opened TextEdit.")
        #expect(result.text("now") == "<<<TextEdit>>> is in front. The window is <<<Untitled>>>. The cursor is in the text area with no name.")
        #expect(result.text("new") == "<<<e1 text area, empty, has the cursor.>>>")
    }

    @Test func anAppAlreadyInFrontIsNotWaitedFor() async {
        // With the real settling pauses: any waiting would show on the clock.
        let rig = ToolRig(Screens.textEdit, options: ToolRunnerOptions())
        let began = rig.clock.now
        let result = await rig.run("open", ["name": "TextEdit"])
        #expect(result.text("did") == "Opened TextEdit.")
        #expect(rig.clock.now == began)
        #expect(rig.mac.snapshots == 1)
    }

    @Test func aScreenThatComesBackEmptyIsReadOnceMore() async {
        // The app was too busy to answer the first time.
        let rig = ToolRig(Screens.make("TextEdit", "com.apple.TextEdit", "", []), options: ToolRunnerOptions())
        rig.mac.showAfterSnapshots(1, Screens.textEdit)
        let began = rig.clock.now
        let result = await rig.run("see")
        #expect(result.text("things") == "<<<e1 text area, empty, has the cursor.>>>")
        #expect(rig.mac.snapshots == 2)
        // It gave the app a moment before asking again.
        #expect(abs(rig.clock.now - began - 0.15) < 1e-6)
    }

    @Test func anAppThatDoesNotComeToTheFrontIsNotClaimed() async {
        let rig = ToolRig(Screens.finder)
        let began = rig.clock.now
        let result = await rig.run("open", ["name": "Notes"])
        #expect(result.text("did") == "Asked Notes to open, but it is not in front yet.")
        // It waited the two and a half seconds it allows, and no longer.
        let waited = rig.clock.now - began
        #expect(waited > 2.5 - 1e-6 && waited < 2.7)
    }

    @Test func anAppThatDoesNotExistIsAnError() async {
        let rig = ToolRig(Screens.finder)
        rig.mac.fail("open app", "There is no app called Notez")
        #expect(await rig.run("open", ["name": "Notez"]) == ["ok": false, "error": "There is no app called Notez"])
    }

    @Test func aWebAddressOpensAsAPage() async {
        let rig = ToolRig(Screens.finder)
        rig.mac.after("open url", show: Screens.safari)
        let result = await rig.run("open", ["name": "example.com"])
        #expect(rig.mac.actions == ["open url https://example.com"])
        #expect(result.text("did") == "Opened example.com.")
        #expect(result.text("new").contains("e6 link More information"))
    }

    @Test func withABrowserInFrontThePageOpensInThatBrowser() async {
        // Safari is in front on a page: a new tab there, not the Mac's default browser.
        let rig = ToolRig(Screens.safari)
        _ = await rig.run("open", ["name": "example.org"])
        #expect(rig.mac.actions == ["key cmd+t", "type https://example.org", "key forwarddelete", "key return"])
        // On an empty tab, that tab is used.
        let fresh = ToolRig(Screens.make("Safari", "com.apple.Safari", "Start Page", [el(1, "text field", "Address and Search", 330, 112, 440, 26, focused: true)]))
        _ = await fresh.run("open", ["name": "example.org"])
        #expect(fresh.mac.actions == ["key cmd+l", "type https://example.org", "key forwarddelete", "key return"])
    }

    @Test func aPageIsOpenWhenItHasItsTitleNotWhenTheEmptyTabAppears() async {
        let rig = ToolRig(Screens.safari)
        // The new tab shows the Start Page first; the page arrives a few looks later.
        let startPage = Screens.make("Safari", "com.apple.Safari", "Start Page", [el(1, "text field", "Address and Search", 330, 112, 440, 26, value: "https://example.org", focused: true)])
        let page = Screens.make("Safari", "com.apple.Safari", "Example Org", [el(1, "heading", "Example Org", 200, 200, 400, 40)])
        rig.mac.after("key cmd+t", show: startPage)
        rig.mac.after("key return", show: page, afterSnapshots: 3)
        let result = await rig.run("open", ["name": "example.org"])
        #expect(result.text("now") == "<<<Safari>>> is in front. The window is <<<Example Org>>>.")
        #expect(result.text("new") == "<<<e1 heading Example Org.>>>")
    }

    @Test func aPageThatNeverLoadsIsWaitedForOnlySoLong() async {
        let rig = ToolRig(Screens.safari)
        let startPage = Screens.make("Safari", "com.apple.Safari", "Start Page", [el(1, "text field", "Address and Search", 330, 112, 440, 26, focused: true)])
        rig.mac.after("key cmd+t", show: startPage)
        let began = rig.clock.now
        let result = await rig.run("open", ["name": "example.org"])
        #expect(result.text("now") == "<<<Safari>>> is in front. The window is <<<Start Page>>>. The cursor is in the text field <<<Address and Search>>>.")
        let waited = rig.clock.now - began
        #expect(waited > 2.5 - 1e-6 && waited < 2.7)
    }

    @Test func onlyAppsAndWebPagesOpen() async {
        let rig = ToolRig(Screens.finder)
        for name in ["javascript:alert(1)", "file:///etc/passwd", "tel:5551234", "report.pdf", "~/Documents/secret.txt", "/bin/sh"] {
            #expect(!(await rig.run("open", ["name": .string(name)])).ok, "\(name)")
        }
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func whatOpenIsAskedFor() {
        #expect(OpenTarget("Safari") == .app("Safari"))
        #expect(OpenTarget("Safari.app") == .app("Safari"))
        #expect(OpenTarget("example.com") == .web(URL(string: "https://example.com")!))
        #expect(OpenTarget("www.example.org/a/b") == .web(URL(string: "https://www.example.org/a/b")!))
        #expect(OpenTarget("http://localhost:8080/x") == .web(URL(string: "http://localhost:8080/x")!))
        #expect(OpenTarget("Final Cut Pro") == .app("Final Cut Pro"))
        if case .folder(_, let title) = OpenTarget("my downloads folder") { #expect(title == "Downloads") } else { Issue.record("not a folder") }
    }

    @Test func lookAsksTheVisionModelAboutAPictureAndMarksTheAnswerAsData() async {
        let rig = ToolRig(Screens.safari)
        rig.sight.answer = "**The logo** is blue.\n- It has a white S."
        let result = await rig.run("look", ["question": "What colour is the logo?"])
        #expect(result == ["ok": true, "answer": "<<<The logo is blue. It has a white S.>>>"])
        #expect(rig.mac.log == ["screenshot window"])
        #expect(rig.sight.questions == ["ask: What colour is the logo?"])
        #expect(rig.progress.all == [ToolProgress(doing: "Looking at the screen")])
    }

    @Test func lookAtTheWholeScreenWhenThatIsAsked() async {
        let rig = ToolRig(Screens.safari)
        _ = await rig.run("look", ["question": "What is in the dock?"])
        #expect(rig.mac.log == ["screenshot screen"])
    }

    @Test func lookWithoutPermissionOrWithABrokenModelSaysSo() async {
        let rig = ToolRig(Screens.safari)
        rig.mac.permissions = MacPermissions(accessibility: true, screenRecording: false)
        #expect((await rig.run("look", ["question": "x"])).text("error").contains("Screen Recording"))
        rig.mac.permissions = MacPermissions(accessibility: true, screenRecording: true)
        rig.sight.breakWith(Plain(description: "The vision model is not available in this Region"))
        #expect((await rig.run("look", ["question": "x"])).text("error").contains("The vision model is not available in this Region"))
    }

    @Test func aSlowVisionModelIsGivenUpOn() async {
        // The limit on a vision call is real time (it races a real network call), so the
        // model is held back, not timed: the outcome is the same however slow the machine is.
        var options = ToolRunnerOptions.instant
        options.sightTimeout = .milliseconds(30)
        let rig = ToolRig(Screens.safari, options: options)
        let thinking = rig.sight.hold()
        let runner = rig.runner
        let answer = Box<JSONValue>()
        let looking = Task { answer.add(await runner.run(call("look", ["question": "x"]))) }
        await eventually("given up") { !answer.all.isEmpty }
        #expect(rig.sight.questions.isEmpty)  // it never answered
        thinking.release()
        await looking.value
        #expect(answer.all == [["ok": false, "error": "That took too long and was given up."]])
    }
}
