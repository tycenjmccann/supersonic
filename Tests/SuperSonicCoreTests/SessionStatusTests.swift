// What the display is told, in order, and what happens when things fail.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

/// Equal but for the rounding of sums on the clock.
private func near(_ value: Double?, _ wanted: Double) -> Bool {
    guard let value else { return false }
    return abs(value - wanted) < 1e-6
}

@Suite struct SessionStatusTests {
    @Test func aSpokenTurnWithAToolGoesThroughThePhasesInOrder() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.userSpeaking(true))
        await rig.caughtUp()
        #expect(rig.session.status.phase == .hearing)
        rig.voice.emit(.userSpeaking(false))
        rig.voice.emit(.userTranscript("click the close button"))
        await rig.caughtUp()
        #expect(rig.session.status.phase == .thinking)
        #expect(rig.session.status.heard == "click the close button")
        rig.voice.emit(.toolCall(call("click", ["target": "close"])))
        await rig.idle()
        await eventually("the display saw it act on the button") {
            rig.statuses.all.contains { $0.phase == .acting && $0.doing == "Clicking Close" && $0.target == CGRect(x: 900, y: 600, width: 80, height: 28) }
        }
        // The result is in: thinking again, the highlight gone.
        #expect(rig.voice.results.count == 1)
        #expect(rig.session.status.phase == .thinking)
        #expect(rig.session.status.target == nil && rig.session.status.doing.isEmpty)
        rig.modelSays("Done.")
        await rig.caughtUp()
        #expect(rig.session.status.phase == .speaking)
        #expect(rig.session.status.saying == "Done.")
        rig.audio.finishPlaying()
        await rig.pass(0.3)
        #expect(rig.session.status.phase == .listening)
        await eventually("the display saw every phase in order") {
            rig.phases == [.connecting, .listening, .hearing, .thinking, .acting, .thinking, .speaking, .listening]
        }
        await rig.session.stop()
    }

    @Test func speakingLastsUntilTheSpeakerRunsDryNotUntilTheModelStopsSending() async {
        let rig = await SessionRig().started()
        rig.modelSays("A long answer that takes a while to play.")
        await rig.pass(30)
        #expect(rig.session.status.phase == .speaking)  // the turn is complete, the audio is not
        rig.audio.finishPlaying()
        await rig.pass(0.01)
        #expect(rig.session.status.phase == .listening)
        await rig.session.stop()
    }

    @Test func aGapInTheVoiceShorterThanAQuarterSecondIsNotTheEndOfSpeaking() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.audio(Data(count: 960)))
        await rig.caughtUp()
        rig.audio.finishPlaying()  // the speaker ran dry between two sentences
        await rig.pass(0.2)
        #expect(rig.session.status.phase == .speaking)
        await rig.pass(0.1)
        #expect(rig.session.status.phase == .listening)
        await rig.session.stop()
    }

    @Test func whatTheModelSaysBuildsUpSentenceBySentenceAndStartsAgainNextTurn() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.assistantText("Safari is open."))
        rig.voice.emit(.assistantText("Safari is open."))  // the service's second copy
        rig.voice.emit(.assistantText("The page is Example Domain."))
        await rig.caughtUp()
        #expect(rig.session.status.saying == "Safari is open. The page is Example Domain.")
        rig.voice.emit(.turnComplete)
        rig.voice.emit(.assistantText("Done."))
        await rig.caughtUp()
        #expect(rig.session.status.saying == "Done.")
        await rig.session.stop()
    }

    @Test func theSameReplyTwiceRunningIsSaidOnce() async {
        let rig = await SessionRig().started()
        await rig.modelSpoke("Done. Twelve.")
        // The model says it again for the next tool result, with nothing in between.
        rig.modelSays("Done. Twelve.")
        await rig.caughtUp()
        #expect(rig.played == 2)  // only the first reply's two chunks
        #expect(rig.traces.all.filter { $0 == .said("Done. Twelve.") }.count == 1)
        // After the user speaks, the same words are a new answer.
        rig.say("say that again")
        rig.modelSays("Done. Twelve.")
        await rig.caughtUp()
        #expect(rig.played == 4)
        // And a different reply is never held back.
        rig.audio.finishPlaying()
        rig.modelSays("Anything else?")
        await rig.caughtUp()
        #expect(rig.played == 6)
        await rig.session.stop()
    }

    @Test func theSameReplyAWhileLaterIsSaidAgain() async {
        let rig = await SessionRig().started()
        await rig.modelSpoke("Done.")
        await rig.pass(9)
        rig.modelSays("Done.")
        await rig.caughtUp()
        #expect(rig.played == 4)
        await rig.session.stop()
    }

    @Test func readingAndLookingAreThinkingNotActing() async {
        let rig = await SessionRig(Screens.safari).started()
        rig.voice.emit(.toolCall(call("look", ["question": "what colour?"])))
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        await eventually("the display said it was looking") { rig.statuses.all.contains { $0.phase == .thinking && $0.doing == "Looking at the screen" } }
        #expect(!rig.phases.contains(.acting))
        await rig.session.stop()
    }

    @Test func aReplyThatNeverComesDoesNotLeaveItThinkingForEver() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.userSpeaking(true))
        rig.voice.emit(.userSpeaking(false))  // a cough: no transcript, no reply
        await rig.pass(11)
        #expect(rig.session.status.phase == .thinking)
        await rig.pass(1.5)
        #expect(rig.session.status.phase == .listening)
        await rig.session.stop()
    }

    @Test func aNoticeIsShownForAFewSecondsAndAnErrorSetsTheErrorPhaseUntilLifeGoesOn() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.notice("Reconnecting"))
        await rig.pass(3.5)
        #expect(rig.session.status.notice == "Reconnecting")
        await rig.pass(1)
        #expect(rig.session.status.notice == nil)
        rig.voice.emit(.error("The network dropped."))
        await rig.caughtUp()
        #expect(rig.session.status.phase == .error)
        #expect(rig.session.status.error == "The network dropped.")
        rig.voice.emit(.userSpeaking(true))
        await rig.caughtUp()
        #expect(rig.session.status.error == nil)
        #expect(rig.session.status.phase == .hearing)
        await rig.session.stop()
    }
}

@Suite struct SessionErrorTests {
    @Test func aSessionThatCannotStartSaysWhyAndCleansUp() async {
        let rig = SessionRig()
        rig.voice.failToStart(Plain(description: "Sign in to AWS first: run aws sso login."))
        await rig.session.start()
        await eventually("error shown") { rig.statuses.all.last?.phase == .error }
        #expect(rig.session.status.error == "Sign in to AWS first: run aws sso login.")
        #expect(!rig.audio.log.contains("start"))
        #expect(rig.audio.log.contains("stop"))
        // Stop clears it.
        await rig.session.stop()
        await eventually("off") { rig.statuses.all.last?.phase == .off && rig.statuses.all.last?.error == nil }
    }

    @Test func aMicrophoneThatCannotOpenSaysWhy() async {
        let rig = SessionRig()
        rig.audio.failToStart(Plain(description: "The microphone is not allowed."))
        await rig.session.start()
        #expect(rig.session.status.phase == .error)
        #expect(rig.session.status.error == "The microphone is not allowed.")
        #expect(rig.voice.log.last == "stop")
    }

    @Test func theServiceClosingWithAReasonIsAnErrorAndWithoutOneIsOff() async {
        let failed = await SessionRig().started()
        failed.voice.emit(.closed("The voice service ended the session."))
        await eventually("error") { failed.session.status.phase == .error && failed.session.status.error == "The voice service ended the session." }
        await eventually("audio closed") { failed.audio.log.suffix(2) == ["flush", "stop"] }

        let ended = await SessionRig().started()
        ended.voice.emit(.closed(nil))
        await eventually("off") { ended.session.status.phase == .off && ended.audio.log.last == "stop" }
        #expect(ended.session.status.error == nil)
    }

    @Test func theEventStreamEndingWithNoWordIsAnError() async {
        let rig = await SessionRig().started()
        rig.voice.end()
        await eventually("error") { rig.session.status.phase == .error }
        #expect(rig.session.status.error == "The voice session ended unexpectedly. Start again.")
    }

    @Test func aToolFailureIsAResultNotASessionError() async {
        let rig = await SessionRig().started()
        rig.mac.fail("press", "'Close' is gone")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "t")))
        await rig.idle()
        #expect(rig.voice.results == [#"t {"error":"'Close' is gone","ok":false}"#])
        #expect(rig.session.status.error == nil)
        await rig.session.stop()
    }
}

@Suite struct SessionTimingTests {
    @Test func eachTurnsTimesAreRecorded() async {
        let rig = await SessionRig().started()
        rig.mac.takes(0.05)  // every action on the Mac lasts 50 ms on the clock
        rig.voice.emit(.userSpeaking(true))
        rig.voice.emit(.userSpeaking(false))
        await rig.pass(0.03)
        rig.voice.emit(.userTranscript("click close"))
        await rig.pass(0.03)
        rig.voice.emit(.toolCall(call("click", ["target": "close"])))
        await rig.idle()
        await rig.pass(0.04)
        rig.modelSays("Done.")
        await rig.caughtUp()

        #expect(rig.session.timings.count == 1)
        let turn = rig.session.timings.first ?? TurnTiming()
        #expect(turn.heard == "click close")
        #expect(near(turn.toTranscript, 0.03))
        #expect(near(turn.toFirstToolCall, 0.06))
        #expect(turn.tools.map(\.name) == ["click"])
        #expect(near(turn.tools.first?.ran, 0.05))
        #expect(near(turn.tools.first?.resultToAudio, 0.04))
        #expect(turn.tools.first?.resultToNextCall == nil)
        #expect(near(turn.toFirstAudio, 0.15))
        #expect(near(turn.toTurnEnd, 0.15))
        let table = TurnTiming.table(rig.session.timings)
        #expect(table.contains("click close"))
        #expect(table.contains("click 0.05 > audio 0.04"))
        await rig.session.stop()
    }

    @Test func aTypedTurnAndAChainOfTools() async {
        let rig = await SessionRig(Screens.finder).started()
        rig.mac.after("open app TextEdit", show: Screens.textEdit)
        await rig.session.send(text: "open TextEdit and type hello")
        await rig.pass(0.25)
        rig.voice.emit(.toolCall(call("open", ["name": "TextEdit"])))
        await rig.idle()
        await rig.pass(0.5)
        rig.voice.emit(.toolCall(call("type", ["text": "hello"])))
        await rig.idle()
        await rig.pass(0.4)
        rig.modelSays("Done.")
        await rig.caughtUp()
        let turn = rig.session.timings.first ?? TurnTiming()
        #expect(turn.typed)
        #expect(turn.toTranscript == nil)
        #expect(near(turn.toFirstToolCall, 0.25))
        #expect(turn.tools.map(\.name) == ["open", "type"])
        #expect(near(turn.tools.at(0)?.resultToNextCall, 0.5) && turn.tools.at(0)?.resultToAudio == nil)
        #expect(near(turn.tools.at(1)?.resultToAudio, 0.4))
        await rig.session.stop()
    }
}
