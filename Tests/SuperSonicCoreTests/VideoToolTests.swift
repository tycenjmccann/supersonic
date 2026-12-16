// record, watch and cut, run against a recorder, a video model and a cutter
// the test plays. Slow work is held back with a Hold, never timed. The
// suites have a time limit only so that a tool which waited for its held job
// would fail its test and not hang the run.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite(.timeLimit(.minutes(1))) struct RecordToolTests {
    @Test func startBeginsARecordingInThePartsFolder() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        #expect(await rig.run("record", ["action": "start"]) == ["ok": true, "did": "Recording the screen now."])
        #expect(rig.recorder.log == ["start " + rig.folder.path])
        #expect(rig.recorder.isRecording)
    }

    @Test func stopFinishesItAndAnswersWithItsLengthAndItsPath() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        _ = await rig.run("record", ["action": "start"])
        let result = await rig.run("record", ["action": "stop"])
        #expect(result == [
            "ok": true, "did": "Stopped recording. The video is 1 minute 5 seconds long. It is now the last video.",
            "path": .string("<<<" + rig.folder.appendingPathComponent("Recording 1.mov").path + ">>>"),
        ])
        #expect(rig.recorder.log.last == "stop")
        // It is the last video: a watch that names none watches it.
        _ = await rig.run("watch", ["ask": "the chart"])
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Recording 1.mov | at most 3"])
    }

    @Test func startingTwiceRecordsOnce() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        _ = await rig.run("record", ["action": "start"])
        #expect(await rig.run("record", ["action": "start"]) == ["ok": true, "did": "The screen is already being recorded."])
        #expect(rig.recorder.log.count == 1)
    }

    @Test func stoppingWhenNothingIsRecordedIsAPlainFailureAndStoppingTwiceTheSameAnswer() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        #expect(await rig.run("record", ["action": "stop"]) == ["ok": false, "error": "Nothing is being recorded. Call record with action start first."])
        _ = await rig.run("record", ["action": "start"])
        let first = await rig.run("record", ["action": "stop"])
        let again = await rig.run("record", ["action": "stop"])
        #expect(again.text("did") == "The recording had already been stopped. The video is 1 minute 5 seconds long. It is now the last video.")
        #expect(again.text("path") == first.text("path"))
        #expect(rig.recorder.log.filter { $0 == "stop" }.count == 1)
    }

    @Test func recordNeedsToKnowWhetherToStartOrStop() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        #expect(await rig.run("record", ["action": "pause"]) == ["ok": false, "error": "record needs action: start or stop."])
        #expect(await rig.run("record") == ["ok": false, "error": "record needs action: start or stop."])
        #expect(rig.recorder.log.isEmpty)
    }

    @Test func aRecorderThatCannotStartIsToldInItsOwnPlainWords() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.recorder.failToStart("The screen cannot be recorded yet. Allow it in System Settings, under Screen Recording.")
        #expect(await rig.run("record", ["action": "start"])
            == ["ok": false, "error": "The screen cannot be recorded yet. Allow it in System Settings, under Screen Recording."])
    }

    @Test func anAgentWithoutVideoPartsHasNoVideoTools() async {
        let plain = ToolRig(Screens.finder)
        #expect(await plain.run("record", ["action": "start"])
            == ["ok": false, "error": "There is no tool called record. The tools are see, click, type, press, scroll, open and look."])
        let rig = VideoRig()
        defer { rig.cleanUp() }
        #expect(await rig.run("fly")
            == ["ok": false, "error": "There is no tool called fly. The tools are see, click, type, press, scroll, open, look, record, watch and cut."])
    }
}

@Suite(.timeLimit(.minutes(1))) struct WhichVideoTests {
    @Test func aPathFromAResultIsTheVideo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let demo = rig.video("Demo day.mov")
        rig.video("Other.mov")
        // As a result gives it, marks and all.
        #expect((await rig.run("watch", ["ask": "the chart", "video": .string("<<<" + demo.path + ">>>")])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Demo day.mov | at most 3"])
        #expect(rig.files.searches.isEmpty)
    }

    @Test func aPathWithNoFileIsAFailureAndNothingIsWatched() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let missing = rig.home.appendingPathComponent("Movies/Gone.mov").path
        #expect(await rig.run("watch", ["ask": "the chart", "video": .string(missing)])
            == ["ok": false, "error": "There is no video at that path. Leave video out for the last video, or give the name the user said."])
        #expect(rig.watcher.started == 0)
        #expect(rig.tools.runner.jobs.current == nil)
    }

    @Test func aFileThatIsNotAVideoIsNotRead() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let notes = rig.video("Notes.txt")
        #expect(!(await rig.run("watch", ["ask": "the chart", "video": .string(notes.path)])).ok)
        // Nor is a document the window in front shows.
        rig.files.front = notes
        #expect((await rig.run("watch", ["ask": "the chart"])).text("ask") == "It is not clear which video is meant. Ask the user for its name, then call watch again with it.")
        #expect(rig.watcher.started == 0)
    }

    @Test func aNameTheUserSaidIsLookedUpAndOneMatchIsUsed() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.video("Team offsite.mp4")
        #expect((await rig.run("watch", ["ask": "the chart", "video": "my video called demo day"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.files.searches == ["demo day"])
        #expect(rig.watcher.log == ["the chart | Demo day.mov | at most 3"])
    }

    @Test func severalMatchesAreOfferedBackAsAQuestion() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Launch teaser.mov")
        rig.video("Launch full.mov")
        #expect(await rig.run("cut", ["ask": "the best part", "video": "launch"]) == [
            "ok": false,
            "ask": "2 videos have that in their name: <<<Launch full>>>, <<<Launch teaser>>>. Ask the user which one, then call cut again with its whole name.",
        ])
        #expect(rig.watcher.started == 0)
        // The whole name then says which.
        #expect((await rig.run("cut", ["ask": "the best part", "video": "Launch teaser"])).ok)
        await eventually("cut") { !rig.notes.all.isEmpty }
        #expect(rig.editor.log.first?.hasPrefix("cut Launch teaser.mov") == true)
    }

    @Test func aNameThatIsAllOfOneVideosNameMeansThatOne() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo.mov")
        rig.video("Demo 2.mov")
        #expect((await rig.run("watch", ["ask": "the chart", "video": "demo"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Demo.mov | at most 3"])
    }

    @Test func aNameNoVideoHasIsAPlainFailure() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        #expect(await rig.run("watch", ["ask": "the chart", "video": "holiday"])
            == ["ok": false, "error": "No video with <<<holiday>>> in its name was found. Ask the user for its name."])
        #expect(rig.watcher.started == 0)
    }

    @Test func aVideoOfThisSessionIsKnownByItsWholeName() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        _ = await rig.run("cut", ["video": "demo day", "ranges": [["start": 1, "end": 4]]])
        // "Demo day clip" is the clip just made, not the video it was cut from, whose name is in it.
        #expect((await rig.run("watch", ["ask": "the chart", "video": "Demo day clip"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Demo day clip.mov | at most 3"])
    }

    @Test func aPathCopiedWrongStillFindsAVideoOfThisSessionByItsFileName() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        _ = await rig.run("cut", ["video": "demo day", "ranges": [["start": 1, "end": 4]]])
        // The folder came back wrong; the file's name is right.
        #expect((await rig.run("watch", ["ask": "the chart", "video": "/Made/SuperSonic/Demo day clip.mov"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Demo day clip.mov | at most 3"])
    }

    @Test func theVideoInFrontCanBeAskedForInThoseWordsAfterAnotherWasMade() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.files.front = rig.video("Shown in front.mov")
        _ = await rig.run("record", ["action": "start"])
        _ = await rig.run("record", ["action": "stop"])
        #expect((await rig.run("watch", ["ask": "the chart", "video": "the video in front"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Shown in front.mov | at most 3"])
    }

    @Test func withNoVideoNamedAndNoneMadeTheOneInFrontIsMeantAndElseAShortQuestion() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        #expect(await rig.run("watch", ["ask": "the chart"])
            == ["ok": false, "ask": "It is not clear which video is meant. Ask the user for its name, then call watch again with it."])
        #expect(rig.watcher.started == 0)
        rig.files.front = rig.video("Shown in front.mov")
        #expect((await rig.run("watch", ["ask": "the chart"])).ok)
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Shown in front.mov | at most 3"])
    }

    @Test func theLastVideoOfTheSessionComesBeforeTheOneInFrontUntilItIsGone() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.files.front = rig.video("Shown in front.mov")
        _ = await rig.run("record", ["action": "start"])
        _ = await rig.run("record", ["action": "stop"])
        #expect((await rig.run("watch", ["ask": "the chart"])).ok)
        await eventually("watched") { rig.notes.all.count == 1 }
        #expect(rig.watcher.log == ["the chart | Recording 1.mov | at most 3"])
        // The recording is deleted: only files that exist are read.
        try? FileManager.default.removeItem(at: rig.folder.appendingPathComponent("Recording 1.mov"))
        #expect((await rig.run("watch", ["ask": "the title"])).ok)
        await eventually("watched") { rig.notes.all.count == 2 }
        #expect(rig.watcher.log.last == "the title | Shown in front.mov | at most 3")
    }
}

@Suite(.timeLimit(.minutes(1))) struct WatchToolTests {
    @Test func watchAnswersAtOnceAndTheMomentsComeLaterInANote() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        let runner = rig.tools.runner
        let answer = Box<JSONValue>()
        let asking = Task { answer.add(await runner.run(call("watch", ["ask": "where the chart appears", "video": "demo day"]))) }
        // The tool is back while the video model is still watching.
        await eventually("the tool answered") { !answer.all.isEmpty }
        #expect(answer.all == [["ok": true, "did": "Watching the video <<<Demo day>>>, which is in the folder <<<Movies>>>, now. It takes a moment: tell the user so in a few words. A note will bring what was found. When it comes, do the rest of what the user asked."]])
        await eventually("the video is with the video model") { rig.watcher.started == 1 }
        #expect(rig.watcher.log.isEmpty)
        #expect(rig.notes.all.isEmpty)
        watching.release()
        await asking.value
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all == [
            "The video <<<Demo day>>> has been watched. One moment fits. First: from 1 minute 2 to 1 minute 21, <<<The chart appears.>>> "
                + "In seconds: 62 to 81. Tell the user where it is in a sentence or two. To cut one out, call cut with its seconds in ranges. To show one, call open with this video's name and the second it starts at as at: do that now if the user asked to see it, open it or have it played.",
        ])
        #expect(rig.tools.runner.jobs.current == nil)
    }

    @Test func aVideoTooBigForTheVideoModelIsShrunkFirstAndTheSmallCopyDoesNotStay() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.watcher.byteLimit = 100
        rig.video("Demo day.mov", bytes: 500)
        _ = await rig.run("watch", ["ask": "the chart", "video": "demo day"])
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.editor.log == ["shrink Demo day.mov under 100 to Demo day small copy.mp4"])
        #expect(rig.watcher.log == ["the chart | Demo day small copy.mp4 | at most 3"])
        #expect(rig.made.isEmpty)
        // The note speaks of the video itself, not of the copy.
        #expect(rig.notes.all.first?.hasPrefix("The video <<<Demo day>>> has been watched.") == true)
    }

    @Test func aVideoSmallEnoughIsWatchedAsItIs() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.watcher.byteLimit = 100
        rig.video("Demo day.mov", bytes: 100)
        _ = await rig.run("watch", ["ask": "the chart", "video": "demo day"])
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.editor.log.isEmpty)
        #expect(rig.watcher.log == ["the chart | Demo day.mov | at most 3"])
    }

    @Test func aWatchThatFailsEndsInANoteInPlainWords() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.watcher.breakWith(VideoError("The video model is not turned on for this account."))
        #expect((await rig.run("watch", ["ask": "the chart", "video": "demo day"])).ok)
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all == ["Watching the video <<<Demo day>>> did not work: <<<The video model is not turned on for this account.>>> Tell the user."])
        #expect(rig.tools.runner.jobs.current == nil)
    }

    @Test func aWatchThatFindsNothingSaysSo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.watcher.moments = []
        _ = await rig.run("watch", ["ask": "a cat", "video": "demo day"])
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all == ["The video <<<Demo day>>> has been watched. Nothing in it fits <<<a cat>>>. Tell the user."])
    }

    @Test func momentsThatAreNotStretchesOfTheVideoAreLeftOut() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.watcher.moments = [
            VideoMoment(range: VideoRange(start: 30, end: 30), what: "Nothing."),
            VideoMoment(range: VideoRange(start: 40, end: 20), what: "Backwards."),
            VideoMoment(range: VideoRange(start: 5, end: 9), what: "The title."),
        ]
        _ = await rig.run("watch", ["ask": "the title", "video": "demo day"])
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all.first?.contains("One moment fits. First: from 5 seconds to 9 seconds, <<<The title.>>>") == true)
    }

    @Test func watchNeedsToBeToldWhatToFind() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        #expect(await rig.run("watch", ["video": "demo day"]) == ["ok": false, "error": "watch needs ask: what to find in the video, in words."])
        #expect(rig.watcher.started == 0)
    }
}

@Suite(.timeLimit(.minutes(1))) struct CutToolTests {
    @Test func cutWithRangesCutsAtOnceIntoThePartsFolderAndOntoTheClipboard() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let result = await rig.run("cut", ["video": "demo day", "ranges": [["start": 62, "end": 81]]])
        #expect(result == [
            "ok": true,
            "did": "Cut a new video, 19 seconds long. It is on the clipboard, so cmd+v pastes it into a post or a message. It is now the last video.",
            "path": .string("<<<" + rig.folder.appendingPathComponent("Demo day clip.mov").path + ">>>"),
        ])
        #expect(rig.editor.log == ["cut Demo day.mov 62-81 to Demo day clip.mov"])
        #expect(rig.made == ["Demo day clip.mov"])
        #expect(rig.files.copied == ["Demo day clip.mov"])
        #expect(rig.notes.all.isEmpty)
        // The new file is now the last video.
        _ = await rig.run("watch", ["ask": "the chart"])
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["the chart | Demo day clip.mov | at most 3"])
    }

    @Test func aNewFileNeverTakesTheNameOfOneThatIsThere() async throws {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        let there = rig.folder.appendingPathComponent("Demo day clip.mov")
        try Data("mine".utf8).write(to: there)
        let result = await rig.run("cut", ["video": "demo day", "ranges": [["start": 1, "end": 4]]])
        #expect(result.text("path") == "<<<" + rig.folder.appendingPathComponent("Demo day clip 2.mov").path + ">>>")
        #expect(rig.made == ["Demo day clip 2.mov", "Demo day clip.mov"])
        #expect(try Data(contentsOf: there) == Data("mine".utf8))
    }

    @Test func aRangeBeyondTheEndOfTheVideoIsRefusedAndOneThatRunsPastItIsCutOffThere() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")  // every video runs three minutes here
        #expect(await rig.run("cut", ["video": "demo day", "ranges": [["start": 300, "end": 320]]])
            == ["ok": false, "error": "The video is only 3 minutes long, so there is nothing at 5 minutes."])
        #expect(rig.editor.log.isEmpty)
        #expect(rig.files.copied.isEmpty)
        _ = await rig.run("cut", ["video": "demo day", "ranges": [["start": 170, "end": 200]]])
        #expect(rig.editor.log == ["cut Demo day.mov 170-180 to Demo day clip.mov"])
    }

    @Test func rangesThatCannotBeReadCutNothing() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        #expect(await rig.run("cut", ["video": "demo day", "ranges": [["start": 81, "end": 62]]])
            == ["ok": false, "error": "cut needs each range as a start and a later end, in seconds from the start of the video."])
        #expect(await rig.run("cut", ["video": "demo day"]) == ["ok": false, "error": "cut needs ranges in seconds, or ask: what to keep, in words."])
        #expect(rig.editor.log.isEmpty)
        #expect(rig.watcher.started == 0)
    }

    @Test func theSameCutAskedForAgainWhenTheRequestIsHeardTwiceIsNotMadeTwice() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let ranges: JSONValue = ["video": "demo day", "ranges": [["start": 5, "end": 15]]]
        rig.tools.gate.userSpoke("cut from five to fifteen of demo day")
        #expect((await rig.run("cut", ranges)).text("did").hasPrefix("Cut a new video"))
        // The request is heard again with more on the end, and the model repeats the first half.
        rig.tools.gate.userSpoke("cut from five to fifteen of demo day and open it")
        #expect(await rig.run("cut", ranges) == ["ok": true, "did": "That was already done a moment ago, so it was not done again."])
        #expect(rig.editor.log.count == 1)
        #expect(rig.made == ["Demo day clip.mov"])
    }

    @Test func aCutterThatFailsIsToldInItsOwnPlainWords() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.editor.breakWith("The video could not be read: it may be damaged.")
        #expect(await rig.run("cut", ["video": "demo day", "ranges": [["start": 1, "end": 4]]])
            == ["ok": false, "error": "The video could not be read: it may be damaged."])
        #expect(rig.files.copied.isEmpty)
    }

    @Test func cutWithAskAnswersAtOnceThenFindsTheBestStretchAndCutsIt() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.watcher.moments = [VideoMoment(range: VideoRange(start: 60, end: 120), what: "The demo works")]
        let watching = rig.watcher.hold()
        let runner = rig.tools.runner
        let answer = Box<JSONValue>()
        let asking = Task { answer.add(await runner.run(call("cut", ["video": "demo day", "ask": "the best part", "seconds": 20]))) }
        // The tool is back while the video model is still choosing.
        await eventually("the tool answered") { !answer.all.isEmpty }
        #expect(answer.all == [["ok": true, "did": "Finding the best 20 seconds of the video <<<Demo day>>> and cutting it. It takes a moment: tell the user so now, and call no more tools yet. The new video is not on the clipboard until a note says it is ready. When that note comes, carry on with the rest of what the user asked for."]])
        await eventually("the video is with the video model") { rig.watcher.started == 1 }
        #expect(rig.watcher.log.isEmpty)
        #expect(rig.editor.log.isEmpty)
        #expect(rig.notes.all.isEmpty)
        watching.release()
        await asking.value
        await eventually("the note") { !rig.notes.all.isEmpty }
        // The video model was asked for one stretch of that length; a minute came back, so twenty seconds around its middle are cut.
        #expect(rig.watcher.log == ["the best part. One stretch about 20 seconds long. | Demo day.mov | at most 1"])
        #expect(rig.editor.log == ["cut Demo day.mov 80-100 to Demo day clip.mov"])
        #expect(rig.files.copied == ["Demo day clip.mov"])
        #expect(rig.notes.all == [
            "The new video is ready. It is 20 seconds long, from 1 minute 20 to 1 minute 40 of <<<Demo day>>>: <<<The demo works.>>> "
                + "It is on the clipboard, so cmd+v pastes it into a post or a message. Its path is <<<" + rig.folder.appendingPathComponent("Demo day clip.mov").path
                + ">>>. If the user asked for more to be done with it, do that now, then tell them the video is ready and what you did. If not, tell them it is ready.",
        ])
        // And it is the last video.
        rig.watcher.moments = []
        _ = await rig.run("watch", ["ask": "the chart"])
        await eventually("watched") { rig.notes.all.count == 2 }
        #expect(rig.watcher.log.last == "the chart | Demo day clip.mov | at most 3")
    }

    @Test func pastingWaitsForTheVideoThisRequestIsStillCutting() async {
        let rig = VideoRig(Screens.textEdit)
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        _ = await rig.run("cut", ["video": "demo day", "ask": "the best part", "seconds": 20])
        // The same request goes on to paste: the clipboard still holds whatever was on it before.
        #expect(await rig.run("press", ["keys": "cmd+v"])
            == ["ok": false, "error": "The new video is not ready yet, so it was not pasted. Wait for the note that says it is ready, then press cmd+v."])
        #expect(rig.tools.mac.actions.isEmpty)
        watching.release()
        await eventually("the note") { !rig.notes.all.isEmpty }
        // The new video is on the clipboard now.
        #expect((await rig.run("press", ["keys": "cmd+v"])).ok)
        #expect(rig.tools.mac.actions == ["key cmd+v"])
    }

    @Test func pastingForANewRequestOrDuringAWatchIsNotHeldBack() async {
        let rig = VideoRig(Screens.textEdit)
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        // A watch puts nothing on the clipboard.
        _ = await rig.run("watch", ["video": "demo day", "ask": "the chart"])
        #expect((await rig.run("press", ["keys": "cmd+v"])).ok)
        rig.tools.runner.jobs.cancel()
        // A cut is under way, and the user asks for something else: that paste is theirs to make.
        _ = await rig.run("cut", ["video": "demo day", "ask": "the best part", "seconds": 20])
        rig.tools.gate.userSpoke("paste that into my notes")
        #expect((await rig.run("press", ["keys": "cmd+v"])).ok)
        #expect(rig.tools.mac.actions == ["key cmd+v", "key cmd+v"])
        rig.tools.runner.jobs.cancel()
        watching.release()
    }

    @Test func aChosenCutThatFindsNothingCutsNothing() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.watcher.moments = []
        _ = await rig.run("cut", ["video": "demo day", "ask": "a cat"])
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all == ["Nothing in the video <<<Demo day>>> fits <<<a cat>>>, so nothing was cut. Tell the user."])
        #expect(rig.editor.log.isEmpty)
        #expect(rig.files.copied.isEmpty)
        #expect(rig.made.isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct VideoJobTests {
    @Test func aSecondJobIsToldTheFirstIsStillRunningAndTheSameCallAgainIsNotASecondJob() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        #expect((await rig.run("watch", ["ask": "the chart", "video": "demo day"])).ok)
        await eventually("the first is running") { rig.watcher.started == 1 }
        #expect(await rig.run("cut", ["video": "demo day", "ask": "the best part", "seconds": 20])
            == ["ok": false, "error": "Still watching the video <<<Demo day>>>. Only one video job runs at a time: wait for its note, then ask again."])
        // The model often sends a call again while its answer is on the way.
        #expect(await rig.run("watch", ["ask": "the chart", "video": "demo day"])
            == ["ok": true, "did": "That is already under way. A note will come when it is done: there is nothing more to do or say until then."])
        #expect(rig.watcher.started == 1)
        watching.release()
        await eventually("the note") { rig.notes.all.count == 1 }
        // The place is free again.
        #expect((await rig.run("watch", ["ask": "the title", "video": "demo day"])).ok)
        await eventually("the second note") { rig.notes.all.count == 2 }
        #expect(rig.watcher.started == 2)
    }

    @Test func aChosenCutOfTheSameVideoAskedForAgainInOtherWordsIsTheSameJob() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        #expect((await rig.run("cut", ["video": "demo day", "ask": "the best part", "seconds": 20])).ok)
        #expect(await rig.run("cut", ["video": "demo day", "ask": "the best twenty seconds", "seconds": 20])
            == ["ok": true, "did": "That is already under way. A note will come when it is done: there is nothing more to do or say until then."])
        watching.release()
        await eventually("the note") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.started == 1)
        #expect(rig.editor.log.count == 1)
    }

    @Test func aJobThatTakesTooLongIsGivenUpAndSaysSo() async {
        // The limit is real time (it races a real network call), so the video model is held back, not timed.
        let rig = VideoRig { $0.videoLimit = .milliseconds(30) }
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let watching = rig.watcher.hold()
        _ = await rig.run("watch", ["ask": "the chart", "video": "demo day"])
        await eventually("given up") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all == ["Watching the video <<<Demo day>>> did not work: <<<It took too long and was given up.>>> Tell the user."])
        #expect(rig.watcher.log.isEmpty)  // it never answered
        #expect(rig.tools.runner.jobs.current == nil)
        watching.release()
    }

    @Test func aCancelledJobSaysNothingAndLeavesNothingBehind() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let demo = rig.video("Demo day.mov")
        let cutting = rig.editor.holdCuts()
        _ = await rig.run("cut", ["video": "demo day", "ask": "the best part", "seconds": 20])
        // The file is being written when stop comes.
        await eventually("the cut is under way") { rig.made == ["Demo day clip.mov"] }
        rig.tools.runner.jobs.cancel()
        #expect(rig.tools.runner.jobs.current == nil)
        cutting.release()
        await eventually("the cutter came back") { rig.editor.log.count == 1 }
        await eventually("the half-made file is gone") { rig.made.isEmpty }
        #expect(rig.notes.all.isEmpty)
        #expect(rig.files.copied.isEmpty)
        // The last video is still the one it was.
        #expect(await rig.tools.runner.lastVideo == demo)
    }

    @Test func aJobCancelledWhileTheVideoModelWatchesDoesNotGoOnToCutWhenTheAnswerComes() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        // A video model call that cannot be taken back: it answers though the job was cancelled.
        let watching = rig.watcher.hold(throughCancel: true)
        _ = await rig.run("cut", ["video": "demo day", "ask": "the best part"])
        await eventually("the video is with the video model") { rig.watcher.started == 1 }
        rig.tools.runner.jobs.cancel()
        watching.release()
        await rig.tools.runner.jobs.lastTask?.value
        #expect(rig.watcher.log.count == 1)
        #expect(rig.editor.log.isEmpty)
        #expect(rig.made.isEmpty)
        #expect(rig.files.copied.isEmpty)
        #expect(rig.notes.all.isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1))) struct OpenVideoTests {
    @Test func openTakesAVideosPathFromAResultAndOpensTheFile() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let demo = rig.video("Demo day.mov")
        let result = await rig.run("open", ["name": .string("<<<" + demo.path + ">>>")])
        #expect(rig.tools.mac.actions == ["open url file:Demo day.mov"])
        #expect(result.text("did") == "Opened the video <<<Demo day>>>.")
    }

    @Test func aVideoPathWithNoFileOpensNothing() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let missing = rig.home.appendingPathComponent("Movies/Gone.mov").path
        #expect(await rig.run("open", ["name": .string(missing)]) == ["ok": false, "error": "There is no video at that path."])
        #expect(rig.tools.mac.actions.isEmpty)
    }

    @Test func onlyVideoFilesOpenByPath() {
        #expect(OpenTarget("/Movies/Demo day.mov") == .video(URL(fileURLWithPath: "/Movies/Demo day.mov")))
        #expect(OpenTarget("/Movies/Demo day.MP4") == .video(URL(fileURLWithPath: "/Movies/Demo day.MP4")))
        #expect(OpenTarget("/bin/sh") == .refused("SuperSonic opens apps, web addresses and video files, not other files by their path."))
        #expect(OpenTarget("~/Movies/run.command") == .refused("SuperSonic opens apps, web addresses and video files, not other files by their path."))
    }
}
