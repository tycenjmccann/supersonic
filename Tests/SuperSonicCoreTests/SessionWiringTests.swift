// The session: voice, audio and tools tied together. The test plays the
// voice model (it emits the events the service would) and checks what
// reaches the speaker, the Mac and the model.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct SessionWiringTests {
    @Test func startGivesTheModelThePromptAndTheToolsAndOpensTheAudio() async {
        let rig = await SessionRig().started()
        #expect(rig.voice.started?.system == AgentPrompt.system)
        #expect(rig.voice.started?.tools == AgentTools.all)
        #expect(rig.audio.log == ["start"])
        await eventually("the display saw it connect") { rig.phases == [.connecting, .listening] }
        await rig.session.stop()
        #expect(rig.voice.log.last == "stop")
        #expect(rig.audio.log.suffix(2) == ["flush", "stop"])
        await eventually("off") { rig.statuses.all.last?.phase == .off }
    }

    @Test func theMicrophoneGoesToTheModelUnlessMuted() async {
        let rig = await SessionRig().started()
        rig.audio.hear(Data(count: 640))
        rig.session.setMuted(true)
        rig.audio.hear(Data(count: 320))
        rig.session.setMuted(false)
        rig.audio.hear(Data(count: 960))
        #expect(rig.voice.log == ["audio 640", "audio 960"])
        await eventually("muted shown") { rig.statuses.all.contains { $0.muted } && rig.statuses.all.last?.muted == false }
        await rig.session.stop()
    }

    @Test func theModelsVoiceIsPlayedInOrder() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.audio(Data(count: 100)))
        rig.voice.emit(.audio(Data(count: 200)))
        rig.voice.emit(.audio(Data(count: 300)))
        await rig.caughtUp()
        #expect(rig.audio.log == ["start", "play 100", "play 200", "play 300"])
        await rig.session.stop()
    }

    @Test func talkingOverTheModelEmptiesTheSpeakerAtOnce() async {
        let rig = await SessionRig().started()
        rig.voice.emit(.assistantText("Here is a long answer."))
        rig.voice.emit(.audio(Data(count: 100)))
        rig.voice.emit(.audio(Data(count: 200)))
        rig.voice.emit(.userSpeaking(true))
        rig.voice.emit(.interrupted)
        rig.voice.emit(.audio(Data(count: 300)))  // the model's next reply
        await rig.caughtUp()
        // The flush comes after what was playing and before anything that follows.
        #expect(rig.audio.log == ["start", "play 100", "play 200", "flush", "play 300"])
        #expect(rig.traces.all.contains(.interrupted))
        await eventually("no stale words") { rig.statuses.all.contains { $0.phase == .hearing && $0.saying.isEmpty } }
        await rig.session.stop()
    }

    @Test func levelsReachTheDisplay() async {
        let rig = await SessionRig().started()
        rig.audio.report(mic: 0.4, speaker: 0.1)
        await eventually("levels") { rig.statuses.all.last?.micLevel == 0.4 && rig.statuses.all.last?.speakerLevel == 0.1 }
        rig.session.setMuted(true)
        rig.audio.report(mic: 0.9, speaker: 0.2)
        await eventually("muted mic reads zero") { rig.statuses.all.last?.micLevel == 0 && rig.statuses.all.last?.speakerLevel == 0.2 }
        await rig.session.stop()
    }

    @Test func levelsArePublishedNoMoreOftenThanAsked() async {
        let rig = await SessionRig { $0.levelEvery = 0.06 }.started()
        rig.clock.advance(by: 1)
        rig.audio.report(mic: 0.1, speaker: 0)
        rig.audio.report(mic: 0.2, speaker: 0)  // the same instant: dropped
        rig.clock.advance(by: 0.05)
        rig.audio.report(mic: 0.3, speaker: 0)  // too soon: dropped
        rig.clock.advance(by: 0.02)
        rig.audio.report(mic: 0.4, speaker: 0)
        await eventually("the last level shown") { rig.statuses.all.last?.micLevel == 0.4 }
        #expect(rig.statuses.all.map(\.micLevel).filter { $0 > 0 } == [0.1, 0.4])
        await rig.session.stop()
    }

    @Test func typedTextGoesInAtOnceAndIsShownAsHeard() async {
        let rig = await SessionRig().started()
        await rig.session.send(text: "  open Safari ")
        #expect(rig.voice.texts == ["open Safari"])
        #expect(rig.session.status.heard == "open Safari")
        #expect(rig.session.status.phase == .thinking)
        await rig.session.send(text: "   ")
        #expect(rig.voice.texts.count == 1)
        await rig.session.stop()
    }
}

@Suite struct SessionToolTests {
    @Test func aToolCallIsRunAndItsResultSentBackOnce() async {
        let rig = await SessionRig().started()
        rig.say("click the close button")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "t1")))
        await rig.idle()
        #expect(rig.mac.actions == ["press e8 Close"])
        #expect(rig.voice.results == [#"t1 {"app":"<<<Directory>>>","did":"Clicked the button <<<Close>>>.","ok":true}"#])
        await rig.session.stop()
    }

    @Test func aCallTheServiceRepeatsIsAnsweredOnce() async {
        let rig = await SessionRig().started()
        let same = call("click", ["target": "close"], id: "t1")
        rig.voice.emit(.toolCall(same))
        rig.voice.emit(.toolCall(same))
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        #expect(rig.mac.actions == ["press e8 Close"])
        #expect(rig.session.status.phase != .acting)
        await rig.session.stop()
    }

    @Test func callsRunOneAfterTheOtherInTheOrderAskedAndResultsGoBackInThatOrder() async {
        let rig = await SessionRig(Screens.safari).started()
        // A look and an action asked for in one turn: the look must see the screen as it was.
        let thinking = rig.sight.hold()
        rig.voice.emit(.toolCall(call("look", ["question": "what is the heading?"], id: "first")))
        rig.voice.emit(.toolCall(call("press", ["keys": "cmd+w"], id: "second")))
        rig.voice.emit(.toolCall(call("see", [:], id: "third")))
        await eventually("the picture is with the vision model") { rig.sight.started == 1 }
        await rig.caughtUp()
        // All three calls are in, the look has not come back: the others wait their turn behind it.
        #expect(rig.voice.results.isEmpty)
        #expect(rig.mac.log == ["screenshot window"])
        thinking.release()
        await rig.idle()
        #expect(rig.voice.results.map { String($0.prefix(while: { $0 != " " })) } == ["first", "second", "third"])
        #expect(comes("screenshot window", before: "key cmd+w", in: rig.mac.log))
        await rig.session.stop()
    }

    @Test func aPlanSentAgainWhileItIsStillRunningIsAnsweredButNotRunTwice() async {
        let rig = await SessionRig(Screens.calculator).started()
        let lastPress = rig.mac.hold("press e20")
        rig.say("press seven plus five equals")
        for (n, target) in ["7", "+", "5", "="].enumerated() { rig.voice.emit(.toolCall(call("click", ["target": .string(target)], id: "a\(n)"))) }
        await eventually("three pressed, the fourth under way") { rig.mac.started.contains("press e20 Equals") }
        // A moment later the model, having seen the first results, sends the rest of its plan again.
        await rig.pass(0.4)
        for (n, target) in ["plus", "5", "equals"].enumerated() { rig.voice.emit(.toolCall(call("click", ["target": .string(target)], id: "b\(n)"))) }
        await rig.caughtUp()
        lastPress.release()
        await rig.idle()
        #expect(rig.mac.actions == ["press e6 7", "press e17 Add", "press e11 5", "press e20 Equals"])
        #expect(rig.voice.results.count == 7)
        #expect(rig.voice.results.suffix(3).allSatisfy { $0.contains("already done") })
        #expect(rig.voice.results.map { String($0.prefix(2)) } == ["a0", "a1", "a2", "a3", "b0", "b1", "b2"])
        await rig.session.stop()
    }

    @Test func inABurstOnlyTheLastResultCarriesTheNewsOfTheScreen() async {
        let rig = await SessionRig(Screens.finder).started()
        let opening = rig.mac.hold("open app")
        rig.mac.after("open app TextEdit", show: Screens.textEdit)
        rig.say("open textedit and type hello")
        rig.voice.emit(.toolCall(call("open", ["name": "TextEdit"], id: "one")))
        rig.voice.emit(.toolCall(call("type", ["text": "Hello"], id: "two")))
        await eventually("the app is opening") { rig.mac.started.contains("open app TextEdit") }
        await rig.caughtUp()
        opening.release()
        await rig.idle()
        // The first result came back while the second call was waiting: no screen list in it.
        #expect(rig.voice.results.count == 2)
        #expect(rig.voice.results.at(0)?.contains(#""new""#) == false)
        #expect(rig.voice.results.at(1)?.contains(#""new":"<<<e1 text area, contains Hello, has the cursor.>>>""#) == true)
        await rig.session.stop()
    }

    @Test func theSameCallMadeAfterItsResultWasSeenIsRunAgain() async {
        let rig = await SessionRig(Screens.safari).started()
        rig.say("press down twice")
        rig.voice.emit(.toolCall(call("press", ["keys": "down"])))
        await rig.idle()
        await rig.pass(0.2)  // the model reads the result and decides: longer than it needs to think
        rig.voice.emit(.toolCall(call("press", ["keys": "down"])))
        await rig.idle()
        #expect(rig.mac.actions == ["key down", "key down"])
        await rig.session.stop()
    }

    @Test func theSameCallSoonerThanTheModelCanThinkWasPlannedBeforeItSawTheResult() async {
        let rig = await SessionRig(Screens.safari).started()
        rig.say("press down")
        rig.voice.emit(.toolCall(call("press", ["keys": "down"], id: "one")))
        await rig.idle()
        // 0.09 s after the result: a new burst, but too soon to be an answer to that result.
        await rig.pass(0.09)
        rig.voice.emit(.toolCall(call("press", ["keys": "down"], id: "two")))
        await rig.idle()
        #expect(rig.mac.actions == ["key down"])
        #expect(rig.voice.results.last?.contains("already done") == true)
        await rig.session.stop()
    }

    @Test func theModelsVoiceKeepsPlayingWhileAToolRuns() async {
        let rig = await SessionRig(Screens.safari).started()
        let thinking = rig.sight.hold()
        rig.voice.emit(.toolCall(call("look", ["question": "what colour?"], id: "slow")))
        await eventually("the tool is running") { rig.sight.started == 1 }
        // The tool has not come back; audio and transcripts are not held up by it.
        rig.voice.emit(.audio(Data(count: 111)))
        rig.voice.emit(.userTranscript("and hurry"))
        await rig.caughtUp()
        #expect(rig.audio.log.contains("play 111"))
        #expect(rig.session.status.heard == "and hurry")
        #expect(rig.voice.results.isEmpty)
        thinking.release()
        await rig.idle()
        #expect(rig.voice.results.count == 1)
        await rig.session.stop()
    }

    @Test func aToolThatHangsIsGivenUpOnAndTheModelIsTold() async {
        // The limit on a whole tool is real time (it races real work), so the work is held
        // back, not timed: the outcome is the same however slow the machine is.
        let rig = await SessionRig(Screens.safari) { $0.toolLimit = 0.05 }.started()
        let stuck = rig.mac.hold("key tab")
        rig.voice.emit(.toolCall(call("press", ["keys": "tab"], id: "stuck")))
        await eventually("given up") { rig.voice.results.count == 1 }
        #expect(rig.voice.results.first == #"stuck {"error":"That took too long and was given up.","ok":false}"#)
        #expect(!rig.mac.actions.contains("key tab"))  // it never came back
        stuck.release()
        await rig.session.stop()
    }
}
