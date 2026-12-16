// Reading the screen and pressing things: what is done, how the result is
// worded, and what is kept between calls.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct SeeAndCacheTests {
    @Test func seeSaysWhatIsInFrontInPlainWords() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("see")
        #expect(result.ok)
        #expect(result.text("front") == "<<<Directory>>> is in front. The window is <<<Directory>>>.")
        #expect(result.text("things") == "<<<e1 text Directory. e2 text field Search, empty. e3 button Search. e4 text Results for Jev. "
            + "e5 button Jev Okafor. e6 button Jev Park. e7 button Jevon Tate. e8 button Close.>>>")
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func seeRightAfterSeeIsFree() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        _ = await rig.run("see")
        #expect(rig.mac.snapshots == 1)
    }

    @Test func clickRightAfterSeeUsesTheSameSnapshotAndHandles() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        let before = rig.mac.snapshots
        let result = await rig.run("click", ["target": "e6"])
        #expect(result.ok)
        #expect(rig.mac.actions == ["press e6 Jev Park"])
        // No new snapshot was needed to find it: the first one after the click is the settle.
        #expect(rig.mac.log.firstIndex(of: "press e6 Jev Park") == before)
    }

    @Test func anythingThatActsDropsTheSnapshot() async {
        for action in [("click", ["target": "Close"] as JSONValue), ("press", ["keys": "tab"]), ("scroll", ["direction": "down"]),
                       ("type", ["text": "hi", "into": "search field"]), ("open", ["name": "TextEdit"])]
        {
            let rig = ToolRig(Screens.directory)
            _ = await rig.run("see")
            _ = await rig.run(action.0, action.1)
            let before = rig.mac.snapshots
            _ = await rig.run("see")
            #expect(rig.mac.snapshots == before + 1, "see after \(action.0) must read the screen again")
        }
    }

    @Test func theUserTouchingTheMacDropsTheSnapshot() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        await rig.runner.screenChanged()
        _ = await rig.run("see")
        #expect(rig.mac.snapshots == 2)
    }

    @Test func anOldSnapshotIsNotReused() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        rig.clock.advance(by: 2.9)
        _ = await rig.run("see")
        #expect(rig.mac.snapshots == 1)  // under three seconds old: still good
        rig.clock.advance(by: 0.2)
        _ = await rig.run("see")
        #expect(rig.mac.snapshots == 2)
    }

    @Test func aHandleUsedAfterTheScreenMovedIsFoundByWhatItWas() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        // A banner appears at the top: every handle below it now has a different number.
        var moved = [el(1, "button", "Dismiss banner", 280, 150, 100, 24)]
        for (index, old) in Screens.directory.elements.enumerated() {
            moved.append(ScreenElement(id: "e\(index + 2)", role: old.role, label: old.label, value: old.value, frame: old.frame.offsetBy(dx: 0, dy: 30),
                                       enabled: old.enabled, focused: old.focused, canPress: old.canPress, canType: old.canType))
        }
        rig.mac.screen = Screens.make("Directory", "com.example.directory", "Directory", moved)
        await rig.runner.screenChanged()
        // The model still says e6, meaning Jev Park. e6 is now Jev Okafor.
        let result = await rig.run("click", ["target": "e6"])
        #expect(result.ok)
        #expect(rig.mac.actions == ["press e7 Jev Park"])
    }

    @Test func aHandleWhoseThingIsGoneIsRefusedNotGuessed() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        rig.mac.screen = Screens.textEdit
        await rig.runner.screenChanged()
        let result = await rig.run("click", ["target": "e6"])
        #expect(!result.ok)
        #expect(result.text("error") == "e6 is out of date: the screen has changed. Call see again, or say what it is in words.")
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aWholeListEntryGivenAsTheTargetIsTakenByItsHandle() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        // The model copied the entry as it read it.
        #expect((await rig.run("click", ["target": "e6 button Jev Park"])).ok)
        #expect(rig.mac.actions == ["press e6 Jev Park"])
        // With a handle that was never shown, the words after it still find the thing.
        let fresh = ToolRig(Screens.directory)
        #expect((await fresh.run("click", ["target": "e99 button Close"])).ok)
        #expect(fresh.mac.actions == ["press e8 Close"])
    }

    @Test func aLongTextCutShortIsSaidToBeCut() async {
        let rig = ToolRig(Screens.textEdit(reading: String(repeating: "word ", count: 2000)))
        let result = await rig.run("see")
        #expect(result.text("more") == "Long text is shown from its start only; that is all that can be read here.")
        #expect(ToolRig(Screens.directory).mac.actions.isEmpty)
        let small = await ToolRig(Screens.directory).run("see")
        #expect(small["more"] == nil)
    }

    @Test func aHandleNeverShownIsRefused() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("click", ["target": "e6"])
        #expect(!result.ok)
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func withoutAccessibilitySeeSaysWhatToDo() async {
        let rig = ToolRig(Screens.directory)
        rig.mac.permissions = MacPermissions(accessibility: false, screenRecording: true)
        let result = await rig.run("see")
        #expect(!result.ok)
        #expect(result.text("error").contains("Privacy and Security, Accessibility"))
    }
}

@Suite struct ClickTests {
    @Test func aNamedButtonIsPressedAndTheResultSaysSo() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("click", ["target": "the Close button"])
        #expect(result == ["ok": true, "did": "Clicked the button <<<Close>>>.", "app": "<<<Directory>>>"])
        #expect(rig.mac.actions == ["press e8 Close"])
        #expect(rig.progress.all.contains(ToolProgress(doing: "Clicking Close", target: Screens.directory.elements[7].frame, acting: true)))
    }

    @Test func theSecondResultIsTheSecondOfTheList() async {
        let rig = ToolRig(Screens.directory)
        rig.mac.after("press e6", show: Screens.make("Directory", "com.example.directory", "Jev Park", [el(1, "text", "", 280, 200, 200, 30, value: "Jev Park")]))
        let result = await rig.run("click", ["target": "second result"])
        #expect(rig.mac.actions == ["press e6 Jev Park"])
        #expect(result.text("did") == "Clicked the button <<<Jev Park>>>.")
        // What changed is said, and the new screen comes with it because the window is a new one.
        #expect(result.text("now") == "The window is now <<<Jev Park>>>.")
        #expect(result.text("new") == "<<<e1 text Jev Park.>>>")
    }

    @Test func aDoubleClickIsARealDoubleClickAtItsCentre() async {
        let rig = ToolRig(Screens.finder)
        let result = await rig.run("click", ["target": "report.pdf", "double": true])
        #expect(rig.mac.actions == ["click 620,195 x2"])
        #expect(result.text("did") == "Double-clicked the row <<<report.pdf>>>.")
    }

    @Test func aNearTieIsHandedBackWithHandlesAndThenTheHandleWorks() async {
        let rig = ToolRig(Screens.photos)
        rig.gate.userSpoke("click edit")
        let tie = await rig.run("click", ["target": "edit"])
        #expect(!tie.ok)
        #expect(tie.text("ask") == "Two things match. e5 is the button <<<Edit>>> at the top right. e6 is the button <<<Edit>>> at the bottom right. "
            + "Ask the user which one, then call click with its handle.")
        #expect(rig.mac.actions.isEmpty)
        rig.gate.userSpoke("the bottom one")
        let picked = await rig.run("click", ["target": "e6"])
        #expect(picked.ok)
        #expect(rig.mac.actions == ["press e6 Edit"])
    }

    @Test func whatTheMacCannotNameIsFoundInAPictureAndReallyClicked() async {
        let rig = ToolRig(Screens.directory)
        rig.sight.point = CGPoint(x: 640, y: 480)
        let result = await rig.run("click", ["target": "the purple star icon"])
        #expect(result.ok)
        #expect(rig.sight.questions == ["point: the purple star icon"])
        #expect(rig.mac.actions == ["click 640,480 x1"])
        #expect(result.text("did").hasPrefix("Clicked where a picture of the screen shows it."))
    }

    @Test func whenThePictureFindsSomethingTheMacCanNameItIsPressedByName() async {
        // The user says "more information"; the link reads "Learn more". The picture finds it.
        var things = Screens.safari.elements
        things[5] = el(6, "link", "Learn more", 200, 340, 150, 20)
        let rig = ToolRig(Screens.make("Safari", "com.apple.Safari", "Example Domain", things))
        rig.sight.point = CGPoint(x: 260, y: 350)
        let result = await rig.run("click", ["target": "More information..."])
        #expect(rig.mac.actions == ["press e6 Learn more"])
        #expect(result.text("did") == "Clicked the link <<<Learn more>>>.")
    }

    @Test func aRiskyThingFoundByPictureIsJudgedByItsRealName() async {
        // Asked for "the paper plane"; what is there is the Send button.
        let rig = ToolRig(Screens.mail)
        rig.sight.point = CGPoint(x: 140, y: 126)
        let result = await rig.run("click", ["target": "the paper plane"])
        #expect(result.text("confirm").contains("Should I press Send?"))
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func whatIsNowhereIsAnErrorAndNothingIsClicked() async {
        let rig = ToolRig(Screens.directory)
        rig.sight.point = nil
        let result = await rig.run("click", ["target": "the purple star icon"])
        #expect(result == ["ok": false, "error": "Nothing on screen matches that. Call see to check what is there.", "app": "<<<Directory>>>"])
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aBrokenVisionModelIsAnErrorNotACrash() async {
        let rig = ToolRig(Screens.directory)
        rig.sight.breakWith(Plain(description: "no network"))
        let result = await rig.run("click", ["target": "the purple star icon"])
        #expect(!result.ok)
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aFailedPressComesBackInPlainWords() async {
        let rig = ToolRig(Screens.directory)
        rig.mac.fail("press e8", "'Close' is covered by another window")
        let result = await rig.run("click", ["target": "close"])
        #expect(result == ["ok": false, "error": "'Close' is covered by another window"])
    }

    @Test func clickNeedsATarget() async {
        let rig = ToolRig(Screens.directory)
        #expect(!(await rig.run("click")).ok)
        #expect(!(await rig.run("click", ["target": ""])).ok)
        #expect(!(await rig.run("click", ["target": "it"])).ok)
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aToolThatDoesNotExistSaysWhichDo() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("teleport", ["to": "the moon"])
        #expect(result.text("error") == "There is no tool called teleport. The tools are see, click, type, press, scroll, open and look.")
    }
}
