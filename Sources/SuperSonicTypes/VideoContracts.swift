// The contracts for the video tools: recording the screen, watching a video
// with a video model, and cutting a video file. As in Contracts.swift, each
// module implements one of these and depends only on this file.
import Foundation

/// A stretch of a video, in seconds from its start.
public struct VideoRange: Sendable, Equatable {
    public let start: Double
    public let end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var length: Double { end - start }
}

/// A stretch of a video and what happens in it.
public struct VideoMoment: Sendable, Equatable {
    public let range: VideoRange
    /// What happens in it, in one sentence.
    public let what: String

    public init(range: VideoRange, what: String) {
        self.range = range
        self.what = what
    }
}

/// A video file on this Mac and how long it runs.
public struct VideoFile: Sendable, Equatable {
    public let url: URL
    public let seconds: Double

    public init(url: URL, seconds: Double) {
        self.url = url
        self.seconds = seconds
    }
}

public struct VideoError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Plain words: what could not be done and why, with the fix where it is known.
    public let description: String

    public init(_ description: String) { self.description = description }
}

/// Records the screen to a movie file, with the Mac's sound and the
/// microphone when macOS allows them.
public protocol ScreenRecording: AnyObject, Sendable {
    var isRecording: Bool { get }
    /// Start recording the display the frontmost window is on, to a new file
    /// in `folder` (made if missing). Throws if a recording is already running.
    func start(in folder: URL) async throws
    /// Stop and finish the file. Throws if nothing is being recorded.
    func stop() async throws -> VideoFile
}

/// Watches a video for the voice model: a video model on Amazon Bedrock.
public protocol VideoWatching: Sendable {
    /// The largest file it takes, in bytes. A bigger one is shrunk first.
    var byteLimit: Int { get }
    /// The stretches of the video that answer the request, best first, at
    /// most `count`. Empty when nothing in the video fits.
    func find(_ ask: String, in video: URL, atMost count: Int) async throws -> [VideoMoment]
}

/// Cuts and shrinks video files on this Mac.
public protocol VideoEditing: Sendable {
    /// How long the video runs.
    func seconds(of video: URL) async throws -> Double
    /// Write a new file holding only these stretches, one after the other in the order given.
    func cut(_ video: URL, keeping ranges: [VideoRange], to output: URL) async throws -> VideoFile
    /// Write a small copy for the video model: the same length and timing,
    /// at most `byteLimit` bytes. Throws when it cannot be made that small
    /// and still be watched.
    func shrink(_ video: URL, under byteLimit: Int, to output: URL) async throws -> VideoFile
}

/// Files, as the Mac's apps see them.
public protocol MacFiles: Sendable {
    /// The file the frontmost window shows, if it shows one.
    func frontDocument() async -> URL?
    /// Put a file on the clipboard, so that pasting into a post or a message attaches it.
    func copyToClipboard(_ file: URL) async
    /// Video files whose name contains these words, newest first.
    func videos(named words: String) async -> [URL]
    /// When no name has all the words: video files that may still be the one meant (a name
    /// with one of the words or a piece of one in it, else the newest of the user's own),
    /// for the caller to choose among. A name is heard, not read: "nick roman seawalk" was
    /// said for nick_robin_c_walks.
    func videos(like words: String) async -> [URL]
}

public extension MacFiles {
    func videos(like words: String) async -> [URL] { [] }
}

/// Plays a video file in the Mac's own player.
public protocol VideoPlaying: Sendable {
    /// Opens the video in front, moves it to `seconds` from its start and plays it from
    /// there. Returns the second it is playing from. Throws, in plain words, when it
    /// could not be opened or moved.
    func play(_ video: URL, at seconds: Double) async throws -> Double
}

/// Everything the video tools need. An agent built without it has no video tools.
public struct VideoParts: Sendable {
    public let recorder: ScreenRecording
    public let watcher: VideoWatching
    public let editor: VideoEditing
    public let files: MacFiles
    /// Where recordings and cuts are written.
    public let folder: URL
    /// Opens a video at a moment and plays it. Without one, a video only opens at its start.
    public let player: VideoPlaying?

    public init(
        recorder: ScreenRecording, watcher: VideoWatching, editor: VideoEditing, files: MacFiles, folder: URL, player: VideoPlaying? = nil
    ) {
        self.recorder = recorder
        self.watcher = watcher
        self.editor = editor
        self.files = files
        self.folder = folder
        self.player = player
    }
}
