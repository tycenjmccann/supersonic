// Files, as the Mac's apps see them: the file the window in front shows, a
// file put on the clipboard so that pasting attaches it, and videos found by
// name with Spotlight.
import AppKit
import ApplicationServices
import CoreServices
import Foundation
import SuperSonicTypes

public struct MacFileFinder: MacFiles {
    private let pasteboard: NSPasteboard.Name

    public init() { self.init(pasteboard: .general) }

    /// For tests: a pasteboard of their own, so the user's clipboard is never touched.
    init(pasteboard: NSPasteboard.Name) { self.pasteboard = pasteboard }

    public func frontDocument() async -> URL? {
        await Background.run {
            FrontWindow.focused()?.string(kAXDocumentAttribute).flatMap(Self.fileURL(fromDocument:))
        }
    }

    /// A window names the document it shows as the text of a URL. Only a file counts:
    /// a browser's window names its web page the same way, and a terminal's names the
    /// folder it is working in.
    static func fileURL(fromDocument text: String) -> URL? {
        guard let url = URL(string: text), url.isFileURL, !url.hasDirectoryPath else { return nil }
        return url
    }

    /// Replaces what is on the clipboard with the file itself, as copying it in Finder does.
    public func copyToClipboard(_ file: URL) async {
        let board = NSPasteboard(name: pasteboard)
        board.clearContents()
        board.writeObjects([file as NSURL])
    }

    public func videos(named words: String) async -> [URL] {
        let wanted = VideoSearch.words(in: words)
        return await Background.run {
            VideoSearch.pick(from: VideoSearch.spotlight(VideoSearch.query(for: wanted)), named: wanted)
        }
    }

    /// The user's own videos that have one of the words, or the start of one, in their name;
    /// with none of those, their newest videos. The caller picks the nearest name.
    public func videos(like words: String) async -> [URL] {
        let wanted = VideoSearch.words(in: words)
        return await Background.run {
            var found = VideoSearch.spotlight(VideoSearch.looseQuery(for: wanted), newest: VideoSearch.lookedLoosely, inHomeOnly: true)
            if found.isEmpty {
                found = VideoSearch.spotlight(VideoSearch.looseQuery(for: []), newest: VideoSearch.lookedLoosely, inHomeOnly: true)
            }
            return found.map(\.url)
        }
    }
}

/// Finding videos by name. Spotlight brings the newest files that fit; which of them
/// are returned and in what order is decided here, so tests check it with made-up files.
enum VideoSearch {
    /// How many files a search returns at most.
    static let most = 10

    /// A file Spotlight found and when it last changed.
    struct Found: Equatable {
        let url: URL
        let changed: Date
    }

    /// The words of a request in lower case: its runs of letters and digits.
    /// "Swap_test FINAL" is swap, test and final.
    static func words(in text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Whether a file's name contains every word, in any order, in either case.
    static func matches(_ name: String, _ words: [String]) -> Bool {
        let name = name.lowercased()
        return words.allSatisfy { name.contains($0) }
    }

    /// The files whose name contains every word, newest first, at most `most` of them.
    static func pick(from found: [Found], named words: [String], atMost most: Int = most) -> [URL] {
        found.filter { matches($0.url.lastPathComponent, words) }
            .sorted { $0.changed > $1.changed }
            .prefix(most)
            .map(\.url)
    }

    /// The Spotlight query for movie files whose name contains every word. The words
    /// are letters and digits only, so nothing in them needs escaping.
    static func query(for words: [String]) -> String {
        (["kMDItemContentTypeTree == \"public.movie\""] + words.map { "kMDItemFSName == \"*\($0)*\"c" })
            .joined(separator: " && ")
    }

    /// The Spotlight query for movie files with any of the words in their name, or the first
    /// letters of one: what was heard as "roman" may be written "robin". Words of one or two
    /// letters are left out, since nearly every name has them.
    static func looseQuery(for words: [String]) -> String {
        var pieces: [String] = []
        for word in words where word.count >= 3 {
            for piece in [word, String(word.prefix(4)), String(word.prefix(3))] where !pieces.contains(piece) { pieces.append(piece) }
        }
        // By ending as well as by kind: Spotlight counts every TypeScript file (.ts) as a movie, and
        // a Mac with code on it has thousands of those, newer than any video.
        let movie = "kMDItemContentTypeTree == \"public.movie\" && (" + endings.map { "kMDItemFSName == \"*.\($0)\"c" }.joined(separator: " || ") + ")"
        guard !pieces.isEmpty else { return movie }
        return movie + " && (" + pieces.map { "kMDItemFSName == \"*\($0)*\"c" }.joined(separator: " || ") + ")"
    }

    /// The endings of the video files the tools read (the same as the core's list).
    static let endings = ["mov", "mp4", "m4v"]

    /// How many files a loose search reads at most.
    static let lookedLoosely = 200

    /// How many of the newest files Spotlight is asked for. A Mac can hold hundreds of
    /// thousands of movies, and reading every one of them takes over a minute.
    static let looked = 50

    /// Runs a Spotlight query and returns the newest files it finds. Spotlight does the
    /// sorting, so only those few are read.
    static func spotlight(_ query: String, newest count: Int = looked, inHomeOnly: Bool = false) -> [Found] {
        guard let search = MDQueryCreate(kCFAllocatorDefault, query as CFString, nil, [kMDItemFSContentChangeDate] as CFArray) else { return [] }
        // A loose search is for the user's own files: not the movies inside apps and the system.
        if inHomeOnly { MDQuerySetSearchScope(search, [kMDQueryScopeHome] as CFArray, 0) }
        MDQuerySetSortOptionFlagsForAttribute(search, kMDItemFSContentChangeDate, kMDQueryReverseSortOrderFlag.rawValue)
        guard MDQueryExecute(search, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<min(count, MDQueryGetResultCount(search))).compactMap { index in
            guard let result = MDQueryGetResultAtIndex(search, index) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(result).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { return nil }
            let changed = MDItemCopyAttribute(item, kMDItemFSContentChangeDate) as? Date ?? .distantPast
            return Found(url: URL(fileURLWithPath: path), changed: changed)
        }
    }
}
