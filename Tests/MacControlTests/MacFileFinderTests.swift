import AppKit
import Foundation
import Testing
@testable import MacControl

@Suite struct FrontDocumentTests {
    @Test func aWindowsDocumentIsReadAsAFile() {
        #expect(MacFileFinder.fileURL(fromDocument: "file:///Volumes/Films/Launch%20demo.mp4")?.path == "/Volumes/Films/Launch demo.mp4")
    }

    @Test func aWebPageIsNotAFile() {
        #expect(MacFileFinder.fileURL(fromDocument: "https://example.com/launch.mp4") == nil)
    }

    @Test func aFolderIsNotAFile() {
        #expect(MacFileFinder.fileURL(fromDocument: "file:///Volumes/Films/") == nil)
    }
}

/// Every one of these uses a pasteboard of its own. The user's clipboard is never read or written.
@Suite struct ClipboardTests {
    static func ownBoard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("supersonic-test-\(UUID().uuidString)"))
    }

    static func file(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-\(UUID().uuidString)-\(name)")
        try Data("not really a movie".utf8).write(to: url)
        return url
    }

    /// The files on a pasteboard, as an app pasting from it reads them.
    static func files(on board: NSPasteboard) -> [String] {
        let found = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return found.map { $0.resolvingSymlinksInPath().path }
    }

    @Test func aCopiedFileIsOnTheClipboardAsAFile() async throws {
        let board = Self.ownBoard()
        defer { board.releaseGlobally() }
        let clip = try Self.file("clip.mp4")
        defer { try? FileManager.default.removeItem(at: clip) }

        await MacFileFinder(pasteboard: board.name).copyToClipboard(clip)
        #expect(Self.files(on: board) == [clip.resolvingSymlinksInPath().path])
        #expect(board.types?.contains(.fileURL) == true)
    }

    @Test func copyingReplacesWhatWasOnTheClipboard() async throws {
        let board = Self.ownBoard()
        defer { board.releaseGlobally() }
        let first = try Self.file("first.mp4"), second = try Self.file("second.mp4")
        defer { for file in [first, second] { try? FileManager.default.removeItem(at: file) } }
        board.clearContents()
        board.setString("words copied earlier", forType: .string)

        let finder = MacFileFinder(pasteboard: board.name)
        await finder.copyToClipboard(first)
        await finder.copyToClipboard(second)
        #expect(Self.files(on: board) == [second.resolvingSymlinksInPath().path])
        #expect(board.string(forType: .string) != "words copied earlier")
    }
}

@Suite struct VideoSearchTests {
    /// A made-up file that last changed `daysAgo` days before a fixed day.
    static func found(_ name: String, daysAgo: Double) -> VideoSearch.Found {
        VideoSearch.Found(url: URL(fileURLWithPath: "/Volumes/Films/\(name)"),
                          changed: Date(timeIntervalSince1970: 1_773_086_707 - daysAgo * 86_400))
    }

    @Test func aRequestIsSplitIntoItsWordsInLowerCase() {
        #expect(VideoSearch.words(in: "  Swap_test FINAL-v2 ") == ["swap", "test", "final", "v2"])
        #expect(VideoSearch.words(in: " . ") == [])
    }

    @Test func aNameFitsWhenItHoldsEveryWordInAnyOrderAndEitherCase() {
        #expect(VideoSearch.matches("Final Demo v2.MP4", ["demo", "final"]))
        #expect(VideoSearch.matches("swap_test.mp4", VideoSearch.words(in: "Swap Test")))
    }

    @Test func aNameMissingOneWordDoesNotFit() {
        #expect(!VideoSearch.matches("Final Demo v2.MP4", ["demo", "draft"]))
    }

    @Test func aLooseSearchAsksForAnyOfTheWordsOrTheStartOfOne() {
        // "roman" was heard for robin: the first letters still find the file.
        let videos = #"kMDItemContentTypeTree == "public.movie" && (kMDItemFSName == "*.mov"c || kMDItemFSName == "*.mp4"c || kMDItemFSName == "*.m4v"c)"#
        #expect(VideoSearch.looseQuery(for: ["nick", "roman", "seawalk"]) == videos
            + #" && (kMDItemFSName == "*nick*"c || kMDItemFSName == "*nic*"c || kMDItemFSName == "*roman*"c || kMDItemFSName == "*roma*"c || "#
            + #"kMDItemFSName == "*rom*"c || kMDItemFSName == "*seawalk*"c || kMDItemFSName == "*seaw*"c || kMDItemFSName == "*sea*"c)"#)
        // A word of one or two letters is in nearly every name: it is not asked for. With no word left, any video.
        #expect(VideoSearch.looseQuery(for: ["c", "to"]) == videos)
        #expect(VideoSearch.looseQuery(for: ["c", "walks"]).contains(#""*walk*"c"#) && !VideoSearch.looseQuery(for: ["c", "walks"]).contains(#""*c*""#))
    }

    @Test func onlyFilesThatFitArePicked() {
        let files = [Self.found("Lava run.mov", daysAgo: 1), Self.found("Kayak run.mp4", daysAgo: 5), Self.found("kayak notes.mov", daysAgo: 3)]
        #expect(VideoSearch.pick(from: files, named: ["kayak", "run"]).map(\.lastPathComponent) == ["Kayak run.mp4"])
    }

    @Test func theNewestComeFirst() {
        let files = [Self.found("Kayak old.mp4", daysAgo: 9), Self.found("Kayak new.mp4", daysAgo: 1), Self.found("Kayak middle.mp4", daysAgo: 4)]
        #expect(VideoSearch.pick(from: files, named: ["kayak"]).map(\.lastPathComponent) == ["Kayak new.mp4", "Kayak middle.mp4", "Kayak old.mp4"])
    }

    @Test func atMostTenAreReturnedAndTheyAreTheNewest() {
        // Twelve files, the oldest listed first: numbers 2 to 11 are the ten newest.
        let files = (0..<12).map { Self.found("Kayak run \($0).mp4", daysAgo: Double(20 - $0)) }
        let picked = VideoSearch.pick(from: files, named: ["kayak"])
        #expect(picked.map(\.lastPathComponent) == (2..<12).reversed().map { "Kayak run \($0).mp4" })
    }
}
