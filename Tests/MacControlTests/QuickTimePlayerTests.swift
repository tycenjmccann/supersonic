import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

@Suite struct QuickTimePlayerTests {
    @Test func theFileAndTheMomentAreArgumentsNeverPartOfTheScript() {
        // A file can be called anything, quotes and all: its name must never be read as script.
        #expect(QuickTimePlayer.script.contains("item 1 of argv") && QuickTimePlayer.script.contains("item 2 of argv"))
        #expect(QuickTimePlayer.script.contains(#"tell application id "com.apple.QuickTimePlayerX""#))
        #expect(!QuickTimePlayer.script.contains("/Users"))
    }

    @Test func whatWentWrongIsSaidInPlainWords() {
        #expect(QuickTimePlayer.reason("29:60: execution error: Not authorized to send Apple events to QuickTime Player. (-1743)") == QuickTimePlayer.notAllowed)
        #expect(QuickTimePlayer.reason("execution error: QuickTime Player got an error: AppleEvent timed out. (-1712)") == QuickTimePlayer.waiting)
        #expect(QuickTimePlayer.reason("execution error: The file could not be opened. (-43)") == "QuickTime Player could not open the video or move it.")
    }

    @Test func aToolThatDoesNotAnswerInTimeIsEndedAndSaidToBeStillAsking() async {
        // macOS's question is still on screen: the script runner does not come back.
        let (status, _, _) = await QuickTimePlayer.run("/bin/sleep", ["30"], input: "", limit: 0.2)
        #expect(status == nil)
        let (ok, out, _) = await QuickTimePlayer.run("/bin/cat", [], input: "24000", limit: 5)
        #expect(ok == 0 && out == "24000")
    }
}

extension LiveChecks {
    /// The real player, on a video named in SUPERSONIC_LIVE_VIDEO. It comes to the front and plays for
    /// a moment (mute the sound first), and its window is closed again.
    @Suite(.enabled(if: ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_VIDEO"] != nil)) struct QuickTime {
        @Test func aVideoOpensAtTheMomentAskedForAndPlaysFromThere() async throws {
            let path = try #require(ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_VIDEO"])
            let video = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let started = Live.now()
            let from = try await QuickTimePlayer().play(video, at: 24)
            Live.note("QuickTime: asked for 24 s, playing from \(from) s, \(Live.ms(Live.now() - started))")
            #expect(abs(from - 24) < 0.5)
            try await Task.sleep(nanoseconds: 1_200_000_000)
            // Where it is now, and whether it is playing; then its window is closed.
            let check = """
                tell application id "com.apple.QuickTimePlayerX"
                    set theMovie to first document whose name is "\(video.lastPathComponent)"
                    set out to ((current time of theMovie) as text) & " " & ((rate of theMovie) as text)
                    close theMovie
                    return out
                end tell
                """
            let (status, out, problem) = await QuickTimePlayer.run("/usr/bin/osascript", ["-e", check], input: "", limit: 10)
            Live.note("QuickTime: 1.2 s later: \(out.trimmingCharacters(in: .whitespacesAndNewlines)) \(problem)")
            #expect(status == 0)
            let parts = out.split(whereSeparator: \.isWhitespace).compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
            #expect(parts.count == 2 && parts[0] > 24.5 && parts[1] == 1)
        }

        /// What a loose search finds on this Mac for the words in SUPERSONIC_LIVE_FIND. Reads only.
        @Test(.enabled(if: ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_FIND"] != nil)) func aLooseSearchOnThisMac() async throws {
            let words = try #require(ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_FIND"])
            let started = Live.now()
            let exact = await MacFileFinder().videos(named: words)
            let loose = await MacFileFinder().videos(like: words)
            Live.note("find \"\(words)\": \(exact.count) word for word, \(loose.count) loosely in \(Live.ms(Live.now() - started)): \(loose.prefix(12).map(\.lastPathComponent))")
            Live.note("in the folders: \(Set(loose.map { $0.deletingLastPathComponent().lastPathComponent }).sorted().prefix(12))")
            #expect(Live.now() - started < 5)
        }
    }
}
