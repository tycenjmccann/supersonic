// Notes from the app wait for silence; risky actions wait for the user; stop
// stops. Time is the test's own clock: `pass` moves it.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct SessionNoteTests {
    @Test func aNoteWaitsWhileTheModelIsSpeakingAndGoesInOnceWhenAllIsQuiet() async {
        let rig = await SessionRig().started()
        rig.modelSays("Here is a long answer.")
        await rig.caughtUp()
        rig.session.note("The download of report.pdf has finished.")
        await rig.pass(30)
        #expect(rig.voice.texts.isEmpty)  // however long it takes: still playing
        rig.audio.finishPlaying()
        await rig.pass(0.1)
        #expect(rig.voice.texts.isEmpty)  // the last word has only just ended
        await rig.pass(0.35)
        #expect(rig.voice.texts == ["[SuperSonic note] The download of report.pdf has finished."])
        await rig.pass(60)
        #expect(rig.voice.texts.count == 1)
        await rig.session.stop()
    }

    @Test func aSpeakerThatNeverFinishesIsEmptiedSoWhatWaitsCanBeSaid() async {
        // Seen live: the speaker never reported its last voice as heard. The app showed
        // "speaking" for 103 seconds and a video's answer, waiting as a note, was never said.
        let rig = await SessionRig().started()
        rig.modelSays("It will take a moment.")
        await rig.caughtUp()
        rig.session.note("The video has been watched.")
        await rig.pass(44)
        #expect(rig.voice.texts.isEmpty && !rig.audio.log.contains("flush") && rig.session.status.phase == .speaking)
        await rig.pass(2)
        #expect(rig.audio.log.contains("flush") && rig.session.status.phase != .speaking)
        #expect(rig.traces.all.contains(.info("the speaker did not finish its voice: it was emptied")))
        await rig.pass(1.5)
        #expect(rig.voice.texts == ["[SuperSonic note] The video has been watched."])
        await rig.session.stop()
    }

    @Test func aNoteWaitsWhileTheUserIsTalkingAndForASecondAfter() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.userSpeaking(true))
        await rig.caughtUp()
        rig.session.note("The build passed.")
        await rig.pass(20)
        #expect(rig.voice.texts.isEmpty)  // the user is still talking
        rig.voice.emit(.userSpeaking(false))
        rig.voice.emit(.userTranscript("thanks"))
        await rig.modelSpoke("You are welcome.")  // 0.3 s after the user's last word
        #expect(rig.voice.texts.isEmpty)
        await rig.pass(0.6)
        #expect(rig.voice.texts.isEmpty)  // quiet, but not for a second yet
        await rig.pass(0.2)
        #expect(rig.voice.texts == ["[SuperSonic note] The build passed."])
        await rig.session.stop()
    }

    @Test func aNoteWaitsForARunningToolAndForTheReplyThatIsOwed() async {
        let rig = await SessionRig(Screens.safari).started()
        let thinking = rig.sight.hold()
        rig.say("what colour is the logo")
        rig.voice.emit(.toolCall(call("look", ["question": "what colour?"])))
        await eventually("the tool is running") { rig.sight.started == 1 }
        rig.session.note("A file arrived.")
        // Long enough that only the running tool is left to hold the note back.
        await rig.pass(13)
        #expect(rig.voice.texts.isEmpty)
        thinking.release()
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        await rig.pass(5)
        // The result has gone in and the model owes a reply: text now would cut it off.
        #expect(rig.voice.texts.isEmpty)
        await rig.modelSpoke("It is blue.")
        await rig.pass(1)
        #expect(rig.voice.texts == ["[SuperSonic note] A file arrived."])
        // The note went in after the tool result, never before.
        #expect(comes("result", before: "text", in: rig.voice.log))
        await rig.session.stop()
    }

    @Test func aReplyThatNeverComesDoesNotHoldANoteBackForEver() async {
        let rig = await SessionRig().started()
        rig.say("hm")  // the model says nothing to this
        rig.session.note("A file arrived.")
        await rig.pass(11)
        #expect(rig.voice.texts.isEmpty)
        await rig.pass(2)
        #expect(rig.voice.texts.count == 1)
        await rig.session.stop()
    }

    @Test func twoNotesGoInOneAtATimeEachIntoSilence() async {
        let rig = await SessionRig().started()
        rig.session.note("First.")
        rig.session.note("Second.")
        await rig.pass(1.5)
        #expect(rig.voice.texts == ["[SuperSonic note] First."])
        await rig.pass(5)
        #expect(rig.voice.texts.count == 1)  // the model owes a reply to the first
        await rig.modelSpoke("First, got it.")
        await rig.pass(1)
        #expect(rig.voice.texts == ["[SuperSonic note] First.", "[SuperSonic note] Second."])
        await rig.session.stop()
    }

    @Test func aNoteIsPlainTextOnOneLine() async {
        let rig = await SessionRig().started()
        rig.session.note("**Done**\n- 4 invoices\n- total $12")
        await rig.pass(1.5)
        #expect(rig.voice.texts == ["[SuperSonic note] Done. 4 invoices. total $12"])
        await rig.session.stop()
    }
}

@Suite struct SessionSafetyTests {
    @Test func aRiskyActionCannotBeConfirmedByTheModelANoteOrAnEcho() async {
        let rig = await SessionRig(Screens.mail).started()
        rig.say("send the email")
        rig.voice.emit(.toolCall(call("click", ["target": "send"], id: "a")))
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        #expect(rig.voice.results.first?.contains("Should I press Send?") == true)

        // The model tries again by itself.
        rig.voice.emit(.toolCall(call("click", ["target": "send"], id: "b")))
        await rig.idle()
        #expect(rig.voice.results.count == 2)

        // The model asks its question; the app sends a note that says yes; the model tries again.
        await rig.modelSpoke("Should I press Send?")
        rig.session.note("yes")
        await rig.pass(1.5)
        #expect(rig.voice.texts == ["[SuperSonic note] yes"])
        rig.voice.emit(.toolCall(call("click", ["target": "send"], id: "c")))
        await rig.idle()
        #expect(rig.voice.results.count == 3)

        // The speaker's sound comes back through the microphone as "user" words.
        rig.voice.emit(.userTranscript("should i press send"))
        rig.voice.emit(.toolCall(call("click", ["target": "send"], id: "d")))
        await rig.idle()
        #expect(rig.voice.results.count == 4)
        #expect(rig.mac.actions.isEmpty)
        #expect(rig.voice.results.allSatisfy { $0.contains("confirm") })

        // The user really answers.
        rig.say("yes")
        rig.voice.emit(.toolCall(call("click", ["target": "send"], id: "e")))
        await rig.idle()
        #expect(rig.voice.results.count == 5)
        #expect(rig.mac.actions == ["press e1 Send"])
        await rig.session.stop()
    }

    @Test func aTypedYesIsTheUsersYes() async {
        let rig = await SessionRig(Screens.mail).started()
        rig.voice.emit(.toolCall(call("click", ["target": "send"])))
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        await rig.session.send(text: "yes")
        rig.voice.emit(.toolCall(call("click", ["target": "send"])))
        await rig.idle()
        #expect(rig.mac.actions == ["press e1 Send"])
        await rig.session.stop()
    }

    @Test func haltStopsTheToolInProgressAndEverythingQueuedAtOnceAndGoesQuiet() async {
        let rig = await SessionRig().started()
        // The press does not come back until the test lets it: what happens meanwhile is not a race.
        let press = rig.mac.hold("press e8")
        rig.voice.emit(.audio(Data(count: 100)))
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "running")))
        rig.voice.emit(.toolCall(call("type", ["text": "hello"], id: "queued1")))
        rig.voice.emit(.toolCall(call("press", ["keys": "return"], id: "queued2")))
        await eventually("the press is under way") { rig.mac.started.contains("press e8 Close") }
        await rig.caughtUp()
        #expect(rig.session.status.phase == .acting)
        rig.session.halt()
        // All three are answered "stopped" while the press is still out.
        await rig.idle()
        #expect(rig.voice.results.count == 3)
        #expect(rig.voice.results.allSatisfy { $0.contains(#""stopped""#) })
        #expect(rig.voice.results.map { String($0.prefix(while: { $0 != " " })) } == ["running", "queued1", "queued2"])
        #expect(!rig.mac.actions.contains("press e8 Close"))
        #expect(rig.audio.log.contains("flush"))
        #expect(rig.traces.all.contains(.halted))

        // Quiet: what the model says next is not played.
        rig.modelSays("Okay, I have stopped.")
        await rig.caughtUp()
        #expect(rig.played == 1)
        #expect(rig.session.status.saying.isEmpty)

        // The press comes back at last: nothing is sent for it, and nothing that was queued runs.
        press.release()
        await eventually("the press came back") { rig.mac.actions.contains("press e8 Close") }
        await rig.idle()
        #expect(rig.voice.results.count == 3)
        #expect(rig.mac.actions == ["press e8 Close"])

        // A new request from the user brings it back.
        rig.say("click close")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "again")))
        await rig.idle()
        #expect(rig.voice.results.count == 4)
        #expect(rig.voice.results.last?.contains(#""ok":true"#) == true)
        rig.modelSays("Done.")
        await rig.caughtUp()
        #expect(rig.played == 3)
        await rig.session.stop()
    }

    @Test func haltAnswersAtOnceEvenWhenTheMacDoesNotComeBack() async {
        let rig = await SessionRig().started()
        // An app that has stopped answering: the press cannot be interrupted and never returns.
        let press = rig.mac.hold("press e8")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "stuck")))
        await eventually("the press is under way") { rig.mac.started.contains("press e8 Close") }
        rig.session.halt()
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        #expect(rig.voice.results.first?.contains(#""stopped""#) == true)
        #expect(!rig.mac.actions.contains("press e8 Close"))  // still out
        press.release()
        await rig.session.stop()
    }

    @Test func stopSaidAloudWhileToolsRunStopsThem() async {
        let rig = await SessionRig().started()
        let press = rig.mac.hold("press e8")
        rig.say("click close then type hello")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "one")))
        rig.voice.emit(.toolCall(call("type", ["text": "hello"], id: "two")))
        await eventually("the press is under way") { rig.mac.started.contains("press e8 Close") }
        rig.voice.emit(.userTranscript("stop"))
        await rig.idle()
        #expect(rig.voice.results.count == 2)
        #expect(rig.voice.results.allSatisfy { $0.contains(#""stopped""#) })
        press.release()
        await eventually("the press came back") { rig.mac.actions.contains("press e8 Close") }
        await rig.idle()
        #expect(rig.mac.actions == ["press e8 Close"])  // the typing never ran
        await rig.session.stop()
    }

    @Test func stopSaidWhenNothingIsRunningIsJustWords() async {
        let rig = await SessionRig().started()
        rig.say("stop")
        await rig.caughtUp()
        #expect(!rig.session.gate.isHalted)
        #expect(AgentSession.asksToStop("Stop."))
        #expect(AgentSession.asksToStop("no no, cancel that"))
        #expect(AgentSession.asksToStop("wait"))
        #expect(!AgentSession.asksToStop("click the stop button in the toolbar now please"))
        #expect(!AgentSession.asksToStop("open Safari"))
        await rig.session.stop()
    }

    @Test func theUsersHandsOnTheMacHoldAnActionBack() async {
        let rig = await SessionRig().started()
        rig.session.userActivity()
        let began = rig.clock.now
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "held")))
        await rig.idle()
        #expect(rig.voice.results == [#"held {"app":"<<<Directory>>>","did":"Clicked the button <<<Close>>>.","ok":true}"#])
        // The press waited until the hands had been still for half a second on the clock.
        let waited = rig.clock.now - began
        #expect(waited > 0.5 - 1e-6 && waited < 0.6)
        // And the display said so before it said it was clicking.
        await eventually("the display showed both") { rig.statuses.all.contains { $0.doing == "Clicking Close" } }
        #expect(comes("Waiting for you", before: "Clicking Close", in: rig.statuses.all.map(\.doing)))
        #expect(!rig.statuses.all.contains { $0.doing == "Waiting for you" && $0.phase == .acting })
        await rig.session.stop()
    }

    @Test func handsThatNeverGoStillEndInAPausedResultAndNothingDone() async {
        let rig = await SessionRig().started()
        let session = rig.session
        rig.session.userActivity()
        // Each time the agent looks again, the user has just moved.
        rig.clock.whenSleeping { session.userActivity() }
        let began = rig.clock.now
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "held")))
        await rig.idle()
        #expect(rig.voice.results == [#"held {"ok":false,"paused":"The user is using the mouse or keyboard, so nothing was done. Ask if you should carry on."}"#])
        #expect(rig.mac.actions.isEmpty)
        let waited = rig.clock.now - began
        #expect(waited > 4 && waited < 4.2)
        await rig.session.stop()
    }
}
