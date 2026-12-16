// The video tools inside a session: what the voice model is given, how a
// background job's note reaches it, and what stop and the end of the session
// do to a job and to a recording. Time is the test's own clock.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

/// A session with video parts, and those parts.
struct VideoSessionRig {
    let video = VideoRig()
    let rig: SessionRig

    init(_ screen: ScreenSnapshot = Screens.directory) {
        rig = SessionRig(screen, video: video.parts)
    }

    func ended() async {
        await rig.session.stop()
        video.cleanUp()
    }
}

@Suite(.timeLimit(.minutes(1))) struct VideoSessionTests {
    @Test func withVideoPartsTheModelGetsThreeMoreToolsAndTheVideoSectionAndWithoutThemNeither() async {
        let with = VideoSessionRig()
        _ = await with.rig.started()
        #expect(with.rig.voice.started?.system == AgentPrompt.system + "\n\n" + AgentPrompt.video)
        // The same tools, with open as it also takes a video and a moment to start it at.
        #expect(with.rig.voice.started?.tools == AgentTools.all.map { $0.name == "open" ? AgentTools.openWithVideo : $0 } + AgentTools.video)
        #expect(with.rig.voice.started?.tools.first { $0.name == "open" }?.schema["properties"]?["at"] != nil)
        #expect(with.rig.voice.started?.tools.map(\.name) == ["see", "click", "type", "press", "scroll", "open", "look", "record", "watch", "cut"])
        await with.ended()

        let without = await SessionRig().started()
        #expect(without.voice.started?.system == AgentPrompt.system)
        #expect(without.voice.started?.tools == AgentTools.all)
        #expect(without.voice.started?.tools.first { $0.name == "open" }?.schema["properties"]?["at"] == nil)
        await without.session.stop()
    }

    @Test func theVideoToolsSayWhatTheyNeed() {
        #expect(AgentTools.record.schema["required"] == ["action"])
        #expect(AgentTools.record.schema["properties"]?["action"]?["enum"] == ["start", "stop"])
        #expect(AgentTools.watch.schema["required"] == ["ask"])
        #expect(AgentTools.watch.schema["properties"]?["video"]?["type"] == "string")
        // Neither ranges nor ask is required of cut: it takes one or the other.
        #expect(AgentTools.cut.schema["required"] == nil)
        #expect(AgentTools.cut.schema["properties"]?["ranges"]?["items"]?["required"] == ["start", "end"])
        #expect(AgentTools.cut.schema["properties"]?["seconds"]?["type"] == "number")
    }

    @Test func aJobsNoteWaitsForSilenceAndGoesToTheModelWithItsMarks() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        it.video.video("Demo day.mov")
        let watching = it.video.watcher.hold()
        rig.say("find where the chart appears in demo day")
        rig.voice.emit(.toolCall(call("watch", ["ask": "where the chart appears", "video": "demo day"], id: "w")))
        await rig.idle()
        // The tool has answered though the video model has not.
        #expect(rig.voice.results == [#"w {"did":"Watching the video <<<Demo day>>>, which is in the folder <<<Movies>>>, now. It takes a moment: tell the user so in a few words. A note will bring what was found. When it comes, do the rest of what the user asked.","ok":true}"#])
        // The model is telling the user so when the answer arrives.
        rig.modelSays("I am watching it now, one moment.")
        await rig.caughtUp()
        watching.release()
        await eventually("the job is over") { rig.session.runner.jobs.current == nil }
        await rig.pass(30)
        #expect(rig.voice.texts.isEmpty)  // still speaking: a note now would cut it off
        rig.audio.finishPlaying()
        await rig.pass(0.4)
        await rig.pass(0.4)
        #expect(rig.voice.texts == [
            "[SuperSonic note] The video <<<Demo day>>> has been watched. One moment fits. First: from 1 minute 2 to 1 minute 21, <<<The chart appears.>>> "
                + "In seconds: 62 to 81. Tell the user where it is in a sentence or two. To cut one out, call cut with its seconds in ranges. To show one, call open with this video's name and the second it starts at as at: do that now if the user asked to see it, open it or have it played.",
        ])
        await it.ended()
    }

    @Test func aCutSentAgainWhileItIsStillBeingMadeIsNotMadeTwice() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        it.video.video("Demo day.mov")
        let cutting = it.video.editor.holdCuts()
        let ranges: JSONValue = ["video": "demo day", "ranges": [["start": 5, "end": 15]]]
        rig.say("cut from five to fifteen of demo day")
        rig.voice.emit(.toolCall(call("cut", ranges, id: "a")))
        await eventually("the cut is under way") { it.video.made == ["Demo day clip.mov"] }
        // The model sends the call again while the first is still out.
        await rig.pass(0.4)
        rig.voice.emit(.toolCall(call("cut", ranges, id: "b")))
        await rig.caughtUp()
        cutting.release()
        await rig.idle()
        #expect(rig.voice.results.count == 2)
        #expect(rig.voice.results.last?.contains("already done") == true)
        #expect(it.video.editor.log.count == 1)
        #expect(it.video.made == ["Demo day clip.mov"])
        await it.ended()
    }

    @Test func escTwiceCancelsAJobAndItSaysNothingAfterwards() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        it.video.video("Demo day.mov")
        let watching = it.video.watcher.hold()
        rig.voice.emit(.toolCall(call("watch", ["ask": "the chart", "video": "demo day"])))
        await rig.idle()
        await eventually("the video is with the video model") { it.video.watcher.started == 1 }
        rig.session.halt()
        #expect(rig.session.runner.jobs.current == nil)
        watching.release()
        // The user asks for something new, and time passes: no note ever comes.
        rig.say("thanks")
        await rig.modelSpoke("You are welcome.")
        await rig.pass(5)
        #expect(rig.voice.texts.isEmpty)
        await it.ended()
    }

    @Test func stoppingTheSessionCancelsAJobAndFinishesTheRecordingAndKeepsItsFile() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        it.video.video("Demo day.mov")
        _ = it.video.watcher.hold()
        rig.voice.emit(.toolCall(call("record", ["action": "start"])))
        rig.voice.emit(.toolCall(call("watch", ["ask": "the chart", "video": "demo day"])))
        await rig.idle()
        await eventually("the video is with the video model") { it.video.watcher.started == 1 }
        #expect(it.video.recorder.isRecording)
        await rig.session.stop()
        #expect(rig.session.runner.jobs.current == nil)
        #expect(it.video.recorder.log == ["start " + it.video.folder.path, "stop"])
        #expect(it.video.made == ["Recording 1.mov"])
        it.video.cleanUp()
    }

    @Test func stopRecordingSaidWhileAToolRunsIsARequestNotTheOrderToStop() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        let press = rig.mac.hold("press e8")
        rig.say("click close")
        rig.voice.emit(.toolCall(call("click", ["target": "close"], id: "c")))
        await eventually("the press is under way") { rig.mac.started.contains("press e8 Close") }
        rig.voice.emit(.userTranscript("stop recording"))
        await rig.caughtUp()
        #expect(!rig.session.gate.isHalted)
        press.release()
        await rig.idle()
        #expect(rig.voice.results == [#"c {"app":"<<<Directory>>>","did":"Clicked the button <<<Close>>>.","ok":true}"#])
        await it.ended()

        // An agent with no video tools has no recording to stop: the words mean stop, as before.
        let plain = await SessionRig().started()
        let held = plain.mac.hold("press e8")
        plain.voice.emit(.toolCall(call("click", ["target": "close"])))
        await eventually("the press is under way") { plain.mac.started.contains("press e8 Close") }
        plain.voice.emit(.userTranscript("stop recording"))
        await plain.caughtUp()
        #expect(plain.session.gate.isHalted)
        held.release()
        await plain.session.stop()
    }

    @Test func stopSaidWhileAToolRunsAlsoCancelsTheJobInTheBackground() async {
        let it = VideoSessionRig()
        let rig = await it.rig.started()
        it.video.video("Demo day.mov")
        let watching = it.video.watcher.hold()
        rig.voice.emit(.toolCall(call("watch", ["ask": "the chart", "video": "demo day"])))
        await rig.idle()
        await eventually("the video is with the video model") { it.video.watcher.started == 1 }
        let press = rig.mac.hold("press e8")
        rig.voice.emit(.toolCall(call("click", ["target": "close"])))
        await eventually("the press is under way") { rig.mac.started.contains("press e8 Close") }
        rig.voice.emit(.userTranscript("stop"))
        await rig.idle()
        #expect(rig.session.gate.isHalted)
        #expect(rig.session.runner.jobs.current == nil)
        press.release()
        watching.release()
        await it.ended()
    }
}
