// The safety rules as they bite in practice: the spoken yes, stop, and the
// user's own hands on the Mac.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct ConfirmationTests {
    @Test func aRiskyClickAsksFirstAndRunsOnlyAfterTheUserSaysYes() async {
        let rig = ToolRig(Screens.mail)
        rig.gate.userSpoke("send the email")
        let first = await rig.run("click", ["target": "the send button"])
        #expect(first == ["ok": false, "confirm": "This needs the user's yes. Ask them: Should I press Send? Call click again the same way only after they say yes."])
        #expect(rig.mac.actions.isEmpty)

        // The model calling again, without the user having spoken, gets the same answer.
        for _ in 0..<3 {
            let again = await rig.run("click", ["target": "the send button"])
            #expect(again.text("confirm").contains("Should I press Send?"))
        }
        #expect(rig.mac.actions.isEmpty)

        rig.gate.userSpoke("yes")
        let done = await rig.run("click", ["target": "the send button"])
        #expect(done.ok)
        #expect(rig.mac.actions == ["press e1 Send"])
    }

    @Test func theSameThingDescribedDifferentlyIsTheSameQuestion() async {
        let rig = ToolRig(Screens.mail)
        _ = await rig.run("click", ["target": "send"])
        rig.gate.userSpoke("go ahead")
        // By handle or by other words, it is still the button Send that was asked about.
        _ = await rig.run("see")
        let done = await rig.run("click", ["target": "e1"])
        #expect(done.ok)
        #expect(rig.mac.actions == ["press e1 Send"])
    }

    @Test func noMeansNo() async {
        let rig = ToolRig(Screens.mail)
        _ = await rig.run("click", ["target": "send"])
        rig.gate.userSpoke("no, not yet")
        let refused = await rig.run("click", ["target": "send"])
        #expect(refused == ["ok": false, "error": "The user said no, so it was not done."])
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func aRiskyThingFoundOnlyInAPictureStillAsks() async {
        let rig = ToolRig(Screens.directory)
        rig.sight.point = CGPoint(x: 500, y: 500)
        let result = await rig.run("click", ["target": "the delete icon"])
        #expect(result.text("confirm").contains("Should I press the delete icon?"))
        #expect(rig.mac.actions.isEmpty)
    }

    @Test func returnInAMessageFieldTypesButHoldsReturnUntilYes() async {
        let rig = ToolRig(Screens.messages)
        rig.gate.userSpoke("tell sam i'll be ten minutes late")
        let first = await rig.run("type", ["text": "I'll be ten minutes late", "into": "message field", "submit": true])
        #expect(!first.ok)
        #expect(first.text("did") == "Typed the text into the text field <<<Message>>>. Return was not pressed.")
        #expect(first.text("confirm") == "This needs the user's yes. Ask them: Should I send it? Call type again the same way only after they say yes.")
        #expect(rig.mac.actions == ["type I'll be ten minutes late"])

        // Asked again before the user answers: nothing more is typed and Return stays unpressed.
        _ = await rig.run("type", ["text": "I'll be ten minutes late", "into": "message field", "submit": true])
        #expect(rig.mac.actions == ["type I'll be ten minutes late"])

        rig.gate.userSpoke("yes, send it")
        let sent = await rig.run("type", ["text": "I'll be ten minutes late", "into": "message field", "submit": true])
        #expect(sent.ok)
        #expect(sent.text("did") == "Pressed Return. The text was already in the field.")
        // The text went in once; Return once.
        #expect(rig.mac.actions == ["type I'll be ten minutes late", "key return"])
    }

    @Test func afterTheYesPressingReturnWorksAsWell() async {
        let rig = ToolRig(Screens.messages)
        _ = await rig.run("type", ["text": "On my way", "submit": true])
        rig.gate.userSpoke("yep")
        let sent = await rig.run("press", ["keys": "return"])
        #expect(sent.ok)
        #expect(rig.mac.actions == ["type On my way", "key return"])
    }

    @Test func aRiskyKeyAsksFirst() async {
        let rig = ToolRig(Screens.finder)
        let first = await rig.run("press", ["keys": "cmd+delete"])
        #expect(first.text("confirm").contains("Should I move the selected item to the Trash?"))
        #expect(rig.mac.actions.isEmpty)
        rig.gate.userSpoke("yes")
        #expect((await rig.run("press", ["keys": "Command+Delete"])).ok)
        #expect(rig.mac.actions == ["key cmd+delete"])
    }

    @Test func inASequenceOfKeysOnlyTheSafeOnesBeforeTheRiskyOneArePressed() async {
        let rig = ToolRig(Screens.finder)
        let result = await rig.run("press", ["keys": "down, cmd+delete, down"])
        #expect(result.text("did") == "Pressed down. cmd+delete was not pressed.")
        #expect(result.text("confirm").contains("Trash"))
        #expect(rig.mac.actions == ["key down"])
    }

    @Test func searchingIsNotSending() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("type", ["text": "Jev", "into": "search field", "submit": true])
        #expect(result.ok)
        #expect(result.text("did") == "Typed the text into the text field <<<Search>>> and pressed Return.")
        #expect(rig.mac.actions == ["focus e2 Search", "type Jev", "key return"])
    }
}

@Suite struct StopAndHandsTests {
    @Test func afterStopNothingActsUntilTheUserAsksAgain() async {
        let rig = ToolRig(Screens.directory)
        rig.gate.halt()
        for attempt in [("click", ["target": "close"] as JSONValue), ("type", ["text": "x"]), ("press", ["keys": "return"]), ("see", [:]), ("open", ["name": "Safari"])] {
            let result = await rig.run(attempt.0, attempt.1)
            #expect(result == ["ok": false, "stopped": "The user pressed stop. Do nothing more and say nothing until they ask for something."])
        }
        #expect(rig.mac.log.isEmpty)
        rig.gate.userStartedSpeaking()
        rig.gate.userSpoke("click close")
        #expect((await rig.run("click", ["target": "close"])).ok)
    }

    @Test func stopInTheMiddleOfAToolStopsItBeforeItsNextStep() async {
        let rig = ToolRig(Screens.directory)
        // Stop arrives while the cursor is going into the field, before the typing.
        let gate = rig.gate
        rig.mac.onStart { step in if step.hasPrefix("focus") { gate.halt() } }
        let result = await rig.run("type", ["text": "Jev", "into": "search field", "submit": true])
        #expect(result.text("stopped") != "")
        #expect(rig.mac.actions == ["focus e2 Search"])
    }

    // The wait for the user's hands runs on the clock the test owns: half a second of
    // still hands, giving up after four seconds, read off the clock afterwards.

    @Test func whileTheUsersHandsAreOnTheMacItWaitsAndThenGivesUp() async {
        let rig = ToolRig(Screens.directory, options: ToolRunnerOptions())
        // The user keeps moving the mouse: every time the dispatcher looks again, they have just moved.
        let gate = rig.gate
        gate.userActive()
        rig.clock.whenSleeping { gate.userActive() }
        let began = rig.clock.now
        let result = await rig.run("click", ["target": "close"])
        #expect(result == ["ok": false, "paused": "The user is using the mouse or keyboard, so nothing was done. Ask if you should carry on."])
        #expect(rig.mac.actions.isEmpty)
        #expect(rig.progress.all.contains(ToolProgress(doing: "Waiting for you")))
        // It gave up after the four seconds it allows: not sooner, and not much later.
        let waited = rig.clock.now - began
        #expect(waited > 4 && waited < 4.2)
    }

    @Test func whenTheHandsGoStillItCarriesOn() async {
        let rig = ToolRig(Screens.directory, options: ToolRunnerOptions())
        rig.gate.userActive()
        let began = rig.clock.now
        let result = await rig.run("click", ["target": "close"])
        #expect(result.ok)
        #expect(rig.mac.actions == ["press e8 Close"])
        // It said it was waiting, and pressed only once the hands had been still for half a second.
        #expect(rig.progress.all.first == ToolProgress(doing: "Waiting for you"))
        #expect(rig.progress.all.last == ToolProgress(doing: "Clicking Close", target: Screens.directory.elements[7].frame, acting: true))
        let pressedAfter = rig.clock.now - began - 0.27  // less the settling pauses after the press
        #expect(pressedAfter > 0.5 - 1e-6 && pressedAfter < 0.6)
    }

    @Test func handsThatMoveAgainStartTheWaitAgain() async {
        let rig = ToolRig(Screens.directory)
        let gate = rig.gate, clock = rig.clock
        gate.userActive()
        let began = clock.now
        let movedAgain = Box<Bool>()
        // 0.3 s into the wait the user moves once more.
        clock.whenSleeping {
            if movedAgain.all.isEmpty, clock.now - began > 0.3 - 1e-6 {
                movedAgain.add(true)
                gate.userActive()
            }
        }
        let result = await rig.run("click", ["target": "close"])
        #expect(result.ok)
        // Half a second from the second movement, not from the first.
        let waited = clock.now - began
        #expect(waited > 0.8 - 1e-6 && waited < 0.9)
    }

    @Test func handsThatWereStillLongEnoughAreNotWaitedFor() async {
        let rig = ToolRig(Screens.directory)
        rig.gate.userActive()
        rig.clock.advance(by: 0.51)
        let began = rig.clock.now
        #expect((await rig.run("click", ["target": "close"])).ok)
        #expect(rig.clock.now == began)
        #expect(!rig.progress.all.contains(ToolProgress(doing: "Waiting for you")))
    }

    @Test func readingTheScreenDoesNotWaitForTheUsersHands() async {
        let rig = ToolRig(Screens.directory)
        rig.gate.userActive()
        let began = rig.clock.now
        #expect((await rig.run("see")).ok)
        // No time passed on the clock: it did not wait.
        #expect(rig.clock.now == began)
        #expect(rig.progress.all == [ToolProgress(doing: "Reading the screen")])
    }
}
