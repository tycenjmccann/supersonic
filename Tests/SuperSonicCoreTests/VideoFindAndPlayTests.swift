// Finding a video whose name was heard wrong, and opening one at a moment.
//
// Seen live: asked to look for a video by its name, find the spot where something
// happens in it, then open that video and play it at that point. The name reached
// the tools as it was heard (as "nick roman seawalk" would be for
// nick_robin_c_walks.mp4) and matched nothing, three times; the tools could not say
// which folder the file was in; and with no way to open a video at a moment, the
// model opened it, typed "24" into the player and played it from the start.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct VideoNameTests {
    static func files(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/Users/sam/Desktop/" + $0) } }

    static func nearest(_ said: String, _ names: String...) -> [String] {
        VideoNames.closest(to: said, among: names.map { URL(fileURLWithPath: "/Users/sam/Desktop/" + $0) }).map(\.lastPathComponent)
    }

    @Test func aNameHeardWrongStillFindsItsVideo() {
        // A name as it is heard, against the file meant and one that only starts alike.
        #expect(Self.nearest("nick roman seawalk", "nick_robin_c_walks.mp4", "nickynick.mp4") == ["nick_robin_c_walks.mp4"])
        #expect(Self.nearest("nick robin seawalk", "nick_robin_c_walks.mp4", "nickynick.mp4") == ["nick_robin_c_walks.mp4"])
        #expect(Self.nearest("nick reuben seawalks", "nick_robin_c_walks.mp4", "nickynick.mp4") == ["nick_robin_c_walks.mp4"])
        // Among the many near misses a loose search brings back: names with a piece of a word in them.
        #expect(Self.nearest("nick roman seawalk", "nickynick.mp4", "WHAT_NICE_IS_16x9.mp4", "nice_v5.mp4", "take3_nice_new.mp4", "nice_animatic.mp4",
                             "marching_band_drums.mp4", "nick_robin_c_walks.mp4") == ["nick_robin_c_walks.mp4"])
        #expect(Self.nearest("birthday party", "garden_tour_v10_part.mp4", "garden_v10_j_part.mp4", "nick_robin_c_walks.mp4") == [])
        // Words run together or apart, a letter off, an ending said or not.
        #expect(Self.nearest("team off sight", "Team offsite.mp4", "Demo day.mov") == ["Team offsite.mp4"])
        #expect(Self.nearest("demo dey", "Team offsite.mp4", "Demo day.mov") == ["Demo day.mov"])
        #expect(Self.nearest("lunch teaser", "Launch teaser.mov", "Product tour.mov") == ["Launch teaser.mov"])
    }

    @Test func aWordThatFitsNothingMeansAnotherVideo() {
        // One word right is not enough: "team meeting" is not Team offsite.
        #expect(Self.nearest("team meeting", "Team offsite.mp4", "Demo day.mov") == [])
        #expect(Self.nearest("birthday party", "nick_robin_c_walks.mp4", "Demo day.mov", "Product tour.mov") == [])
        #expect(Self.nearest("", "Demo day.mov") == [])
        #expect(Self.nearest("demo day") == [])
    }

    @Test func namesAboutAsNearAreAllOffered() {
        // Two fit as well as each other: the user is asked, nothing is guessed.
        #expect(Set(Self.nearest("lunch", "Launch teaser.mov", "Launch full.mov", "Demo day.mov")) == ["Launch teaser.mov", "Launch full.mov"])
        #expect(Set(Self.nearest("demo dey", "Demo day.mov", "Demo day 2.mov")) == ["Demo day.mov", "Demo day 2.mov"])
        // The same file found twice is one file.
        #expect(Self.nearest("demo dey", "Demo day.mov", "Demo day.mov") == ["Demo day.mov"])
    }

    @Test func likenessIsByLettersChangedOrByTheRunOfLettersShared() {
        #expect(VideoNames.alike("robin", "robin") == 1)
        #expect(abs(VideoNames.alike("roman", "robin") - 0.6) < 0.001)  // two letters of five
        #expect(abs(VideoNames.alike("seawalk", "cwalks") - 4.0 / 7) < 0.001)  // "walk" of seven
        #expect(VideoNames.alike("meeting", "offsite") < 0.3)
        #expect(VideoNames.alike("", "x") == 0 && VideoNames.alike("", "") == 0)
        #expect(VideoNames.words(in: "nick_robin_C-Walks (final).mp4") == ["nick", "robin", "c", "walks", "final", "mp4"])
    }
}

@Suite(.timeLimit(.minutes(1))) struct FindVideoByEarTests {
    @Test func watchTakesTheVideoWhoseNameIsNearestToWhatWasHeard() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("nickynick.mp4")
        rig.video("nick_robin_c_walks.mp4")
        let result = await rig.run("watch", ["ask": "where there are three of him doing the seawalk", "video": "Nick Roman Seawalk"])
        #expect(result.ok)
        // The result names the file that was taken and says where it is: the user asked "what folder is it in".
        #expect(result.text("did").hasPrefix("Watching the video <<<nick_robin_c_walks>>>, which is in the folder <<<Movies>>>, now."))
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.watcher.log == ["where there are three of him doing the seawalk | nick_robin_c_walks.mp4 | at most 3"])
        // Word for word first; the loose search only when that found nothing.
        #expect(rig.files.searches == ["nick roman seawalk"] && rig.files.looseSearches == ["nick roman seawalk"])
    }

    @Test func aNameThatFitsWordForWordIsNeverGuessedAt() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.video("Demo dey.mov")
        #expect((await rig.run("watch", ["ask": "the chart", "video": "demo day"])).text("did").hasPrefix("Watching the video <<<Demo day>>>"))
        #expect(rig.files.looseSearches.isEmpty)
    }

    @Test func whenSeveralNamesAreAboutAsNearTheUserIsAsked() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.video("Demo day 2.mov")
        let result = await rig.run("cut", ["video": "demo dey", "ranges": [["start": 1, "end": 5]]])
        #expect(!result.ok)
        #expect(result.text("ask").hasPrefix("No video is called exactly that. The nearest are "))
        #expect(result.text("ask").contains("<<<Demo day>>>") && result.text("ask").contains("<<<Demo day 2>>>"))
        #expect(rig.editor.log.isEmpty)
    }

    @Test func whenNothingIsNearItSaysSoAndTakesNoVideo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let result = await rig.run("watch", ["ask": "the cake", "video": "birthday party"])
        #expect(result == ["ok": false, "error": "No video with <<<birthday party>>> in its name was found. Ask the user for its name."])
        #expect(rig.watcher.started == 0)
    }

    @Test func aVideoThisSessionUsedIsAmongTheNear() async {
        // A recording is not in the user's library until Spotlight has read it: the session knows it anyway.
        let rig = VideoRig()
        defer { rig.cleanUp() }
        _ = await rig.run("record", ["action": "start"])
        _ = await rig.run("record", ["action": "stop"])
        rig.files.library = []
        let result = await rig.run("cut", ["video": "recordin one", "ranges": [["start": 1, "end": 5]]])
        #expect(result.ok && rig.editor.log == ["cut Recording 1.mov 1-5 to Recording 1 clip.mov"])
    }

    @Test func theNoteThatBringsAMomentSaysHowToShowIt() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        _ = await rig.run("watch", ["ask": "the chart", "video": "demo day"])
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect(rig.notes.all[0].hasSuffix("To show one, call open with this video's name and the second it starts at as at: do that now if the user asked to see it, open it or have it played."))
    }
}

@Suite(.timeLimit(.minutes(1))) struct PlayVideoAtAMomentTests {
    @Test func openWithAMomentPlaysTheVideoFromThere() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let video = rig.video("nick_robin_c_walks.mp4")
        rig.tools.mac.after("open", show: Screens.make("QuickTime Player", "com.apple.QuickTimePlayerX", "nick_robin_c_walks.mp4", []))
        let result = await rig.run("open", ["name": "nick_robin_c_walks", "at": 24])
        #expect(result.ok)
        #expect(result.text("did") == "Opened the video <<<nick_robin_c_walks>>>. It is playing from 24 seconds.")
        #expect(rig.player.log == ["play nick_robin_c_walks.mp4 at 24"])
        // The player opened it: it is not opened a second time, and nothing is typed into the player.
        #expect(rig.tools.mac.actions.isEmpty)
        // It is now the video meant by "it".
        #expect((await rig.run("cut", ["ranges": [["start": 24, "end": 30]]])).ok)
        #expect(rig.editor.log == ["cut \(video.lastPathComponent) 24-30 to nick_robin_c_walks clip.mp4"])
    }

    @Test func theMomentIsTakenAsTheModelWritesIt() async {
        for (at, played) in [(JSONValue.number(24.5), "24.5"), (.string("24"), "24"), (.string("1:02"), "62"), (.number(0), "0")] {
            let rig = VideoRig()
            defer { rig.cleanUp() }
            rig.video("Demo day.mov")
            #expect((await rig.run("open", ["name": "demo day", "at": at])).ok)
            #expect(rig.player.log == ["play Demo day.mov at \(played)"], "\(at)")
        }
    }

    @Test func aNameHeardWrongOpensAtTheMomentToo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("nick_robin_c_walks.mp4")
        #expect((await rig.run("open", ["name": "the nick roman seawalk video", "at": 24])).ok)
        #expect(rig.player.log == ["play nick_robin_c_walks.mp4 at 24"])
    }

    @Test func withNoNameItIsTheLastVideo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        _ = await rig.run("watch", ["ask": "the chart", "video": "demo day"])
        await eventually("watched") { !rig.notes.all.isEmpty }
        #expect((await rig.run("open", ["at": 62])).ok)
        #expect(rig.player.log == ["play Demo day.mov at 62"])
    }

    @Test func aPathFromAResultOpensAtAMomentToo() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        let demo = rig.video("Demo day.mov")
        #expect((await rig.run("open", ["name": .string("<<<" + demo.path + ">>>"), "at": 62])).ok)
        #expect(rig.player.log == ["play Demo day.mov at 62"])
    }

    @Test func ifThePlayerCannotBeMovedTheVideoStillOpensAndTheUserIsToldWhy() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.player.breakWith("SuperSonic is not allowed to control QuickTime Player yet.")
        let result = await rig.run("open", ["name": "demo day", "at": 62])
        #expect(result.ok)
        #expect(result.text("did") == "Opened the video <<<Demo day>>> at its start: it could not be moved to 1 minute 2. "
            + "SuperSonic is not allowed to control QuickTime Player yet. Tell the user.")
        #expect(rig.tools.mac.actions == ["open url file:Demo day.mov"])
    }

    @Test func withoutAPlayerAMomentOpensTheVideoAtItsStartAndSaysSo() async {
        let rig = VideoRig(player: false)
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let result = await rig.run("open", ["name": "demo day", "at": 62])
        #expect(result.text("did").hasPrefix("Opened the video <<<Demo day>>> at its start: it could not be moved to 1 minute 2."))
        #expect(rig.tools.mac.actions == ["open url file:Demo day.mov"])
    }

    @Test func aVideosFileNameOpensTheVideoNotAnAppOrAPage() async {
        // Seen live: open with a video's file name came back as "No app matches".
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("nick_robin_c_walks.mp4")
        rig.video("demo.mp4")
        let result = await rig.run("open", ["name": "nick_robin_c_walks.mp4"])
        #expect(result.text("did") == "Opened the video <<<nick_robin_c_walks>>>.")
        // "demo.mp4" reads like a web address; it is the video.
        #expect((await rig.run("open", ["name": "demo.mp4"])).text("did") == "Opened the video <<<demo>>>.")
        #expect(rig.tools.mac.actions == ["open url file:nick_robin_c_walks.mp4", "open url file:demo.mp4"])
        #expect(rig.player.log.isEmpty)  // no moment asked for: it only opens
    }

    @Test func aVideoAskedForLikeAnAppOpensWhenNoAppHasThatName() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("nick_robin_c_walks.mp4")
        rig.tools.mac.fail("open app", "No app matches that name.")
        #expect((await rig.run("open", ["name": "nick robin c walks"])).text("did") == "Opened the video <<<nick_robin_c_walks>>>.")
        // One word is an app's name, not a video's: the app's answer stands.
        let slack = await rig.run("open", ["name": "nick"])
        #expect(!slack.ok && slack.text("error") == "No app matches that name.")
    }

    @Test func appsAndPagesOpenAsBefore() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Safari tricks.mov")
        _ = await rig.run("open", ["name": "Safari"])
        _ = await rig.run("open", ["name": "example.com"])
        #expect(rig.tools.mac.actions == ["open app Safari", "open url https://example.com"])
        #expect(rig.files.searches.isEmpty && rig.player.log.isEmpty)
    }

    @Test func theSameMomentTwiceIsOneOpeningAndAnotherMomentIsAnother() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        let first = CallContext(batch: 1, index: 0, size: 1)
        #expect((await rig.tools.runner.run(call("open", ["name": "demo day", "at": 62]), first)).ok)
        // Sent again before its result was seen: not played twice.
        let again = await rig.tools.runner.run(call("open", ["name": "demo day", "at": 62]), CallContext(batch: 2, index: 0, size: 1, stale: true))
        #expect(again.text("did") == "That step was already done, so it was not done again.")
        #expect((await rig.tools.runner.run(call("open", ["name": "demo day", "at": 90]), CallContext(batch: 3, index: 0, size: 1))).ok)
        #expect(rig.player.log == ["play Demo day.mov at 62", "play Demo day.mov at 90"])
    }

    @Test func aMomentInAVideoWaitsForTheUsersHandsLikeAnyAction() async {
        let rig = VideoRig()
        defer { rig.cleanUp() }
        rig.video("Demo day.mov")
        rig.tools.gate.userActive()
        rig.tools.clock.whenSleeping { rig.tools.gate.userActive() }
        let result = await rig.run("open", ["name": "demo day", "at": 62])
        #expect(result["paused"] != nil && rig.player.log.isEmpty)
    }
}
