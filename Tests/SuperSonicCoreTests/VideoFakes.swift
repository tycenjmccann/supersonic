// Stand-ins for the video parts: a recorder, a video model and a cutter that
// keep a log, and the Mac's files as the test sets them up. Files are real but
// empty, in a folder of the test's own under the temporary directory, so "only
// files that exist are read" and "no file is written over" are checked for real.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

final class FakeRecorder: ScreenRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var recording = false
    private var lines: [String] = []
    private var folder: URL?
    private var count = 0
    private var startError: VideoError?
    private var runs = 65.0

    var isRecording: Bool { lock.withLock { recording } }
    /// "start <folder>", "stop", in order.
    var log: [String] { lock.withLock { lines } }
    /// How long the next recording runs.
    var seconds: Double {
        get { lock.withLock { runs } }
        set { lock.withLock { runs = newValue } }
    }
    func failToStart(_ words: String) { lock.withLock { startError = VideoError(words) } }

    func start(in folder: URL) async throws {
        try lock.withLock {
            if let startError { throw startError }
            if recording { throw VideoError("A recording is already running.") }
            recording = true
            self.folder = folder
            lines.append("start " + folder.path)
        }
    }

    func stop() async throws -> VideoFile {
        let (file, seconds) = try lock.withLock { () -> (URL, Double) in
            guard recording, let folder else { throw VideoError("Nothing is being recorded.") }
            recording = false
            count += 1
            lines.append("stop")
            return (folder.appendingPathComponent("Recording \(count).mov"), runs)
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: Data(count: 10))
        return VideoFile(url: file, seconds: seconds)
    }
}

final class FakeWatcher: VideoWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var limit = 1_000_000
    private var answer: [VideoMoment] = [VideoMoment(range: VideoRange(start: 62, end: 81), what: "The chart appears.")]
    private var broken: Error?
    private var held: Hold?
    private var deaf = false
    private var lines: [String] = []
    private var begun = 0

    var byteLimit: Int {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = newValue } }
    }
    var moments: [VideoMoment] {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }
    func breakWith(_ error: Error) { lock.withLock { broken = error } }
    /// It does not answer until the hold is released, or the asking task is cancelled: a model still watching.
    /// With `throughCancel`, it answers when released even if the asking task was cancelled meanwhile:
    /// a call that cannot be taken back.
    func hold(throughCancel: Bool = false) -> Hold {
        let hold = Hold()
        lock.withLock {
            held = hold
            deaf = throughCancel
        }
        return hold
    }
    /// How many videos it was given, answered or not.
    var started: Int { lock.withLock { begun } }
    /// What it answered: "<ask> | <file name> | at most <count>".
    var log: [String] { lock.withLock { lines } }

    func find(_ ask: String, in video: URL, atMost count: Int) async throws -> [VideoMoment] {
        let (hold, error, deaf) = lock.withLock { () -> (Hold?, Error?, Bool) in
            begun += 1
            return (held, broken, self.deaf)
        }
        if let hold {
            await hold.wait(giveUpOnCancel: !deaf)
            if !deaf { try Task.checkCancellation() }
        }
        if let error { throw error }
        return lock.withLock {
            lines.append("\(ask) | \(video.lastPathComponent) | at most \(count)")
            return answer
        }
    }
}

final class FakeEditor: VideoEditing, @unchecked Sendable {
    private let lock = NSLock()
    private var runs = 180.0
    private var lines: [String] = []
    private var cutHold: Hold?
    private var broken: VideoError?

    /// How long every video runs.
    var length: Double {
        get { lock.withLock { runs } }
        set { lock.withLock { runs = newValue } }
    }
    /// "cut <file> <start>-<end>,... to <new file>", "shrink <file> under <bytes> to <new file>".
    var log: [String] { lock.withLock { lines } }
    /// A cut does not come back until the hold is released, whatever happens to the task that asked.
    func holdCuts() -> Hold {
        let hold = Hold()
        lock.withLock { cutHold = hold }
        return hold
    }
    func breakWith(_ words: String) { lock.withLock { broken = VideoError(words) } }

    func seconds(of video: URL) async throws -> Double { length }

    func cut(_ video: URL, keeping ranges: [VideoRange], to output: URL) async throws -> VideoFile {
        let (hold, error) = lock.withLock { (cutHold, broken) }
        if let error { throw error }
        if FileManager.default.fileExists(atPath: output.path) { throw VideoError("There is already a file with that name.") }
        // The file is there before the cut is over, as a real one being written is.
        FileManager.default.createFile(atPath: output.path, contents: Data("cut".utf8))
        if let hold { await hold.wait() }
        let stretches = ranges.map { "\(VideoWords.exact($0.start))-\(VideoWords.exact($0.end))" }.joined(separator: ",")
        lock.withLock { lines.append("cut \(video.lastPathComponent) \(stretches) to \(output.lastPathComponent)") }
        return VideoFile(url: output, seconds: ranges.reduce(0) { $0 + $1.length })
    }

    func shrink(_ video: URL, under byteLimit: Int, to output: URL) async throws -> VideoFile {
        if FileManager.default.fileExists(atPath: output.path) { throw VideoError("There is already a file with that name.") }
        FileManager.default.createFile(atPath: output.path, contents: Data("small".utf8))
        lock.withLock { lines.append("shrink \(video.lastPathComponent) under \(byteLimit) to \(output.lastPathComponent)") }
        return VideoFile(url: output, seconds: length)
    }
}

final class FakeFiles: MacFiles, @unchecked Sendable {
    private let lock = NSLock()
    private var shown: URL?
    private var all: [URL] = []
    private var clipboard: [String] = []
    private var asked: [String] = []

    /// The file the window in front shows.
    var front: URL? {
        get { lock.withLock { shown } }
        set { lock.withLock { shown = newValue } }
    }
    /// The user's videos, newest first.
    var library: [URL] {
        get { lock.withLock { all } }
        set { lock.withLock { all = newValue } }
    }
    /// The names of the files put on the clipboard, in order.
    var copied: [String] { lock.withLock { clipboard } }
    /// The words each search was made with.
    var searches: [String] { lock.withLock { asked } }

    func frontDocument() async -> URL? { front }
    func copyToClipboard(_ file: URL) async { lock.withLock { clipboard.append(file.lastPathComponent) } }
    func videos(named words: String) async -> [URL] {
        lock.withLock {
            asked.append(words)
            let wanted = words.lowercased().split(separator: " ")
            return all.filter { url in wanted.allSatisfy { url.lastPathComponent.lowercased().contains($0) } }
        }
    }
    /// A loose search brings the user's own videos, as the real one does when it has nothing nearer.
    func videos(like words: String) async -> [URL] {
        lock.withLock {
            loose.append(words)
            return all
        }
    }
    private var loose: [String] = []
    /// The words each loose search was made with.
    var looseSearches: [String] { lock.withLock { loose } }
}

/// A player that keeps a log: "play <file> at <seconds>".
final class FakePlayer: VideoPlaying, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var broken: VideoError?

    var log: [String] { lock.withLock { lines } }
    func breakWith(_ words: String) { lock.withLock { broken = VideoError(words) } }

    func play(_ video: URL, at seconds: Double) async throws -> Double {
        try lock.withLock {
            if let broken { throw broken }
            lines.append("play \(video.lastPathComponent) at \(VideoWords.exact(seconds))")
            return seconds
        }
    }
}

/// The video tools wired to the fakes: one dispatcher, a folder for what it
/// makes, a folder of the user's own videos, and the notes its jobs end in.
struct VideoRig {
    let home: URL
    /// Where recordings and cuts go.
    let folder: URL
    let recorder = FakeRecorder()
    let watcher = FakeWatcher()
    let editor = FakeEditor()
    let files = FakeFiles()
    let player = FakePlayer()
    let parts: VideoParts
    let tools: ToolRig
    let notes = Box<String>()

    init(_ screen: ScreenSnapshot = Screens.finder, player hasPlayer: Bool = true, _ configure: (inout ToolRunnerOptions) -> Void = { _ in }) {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-video-tests-" + UUID().uuidString).standardizedFileURL
        folder = home.appendingPathComponent("Made")
        try? FileManager.default.createDirectory(at: home.appendingPathComponent("Movies"), withIntermediateDirectories: true)
        parts = VideoParts(recorder: recorder, watcher: watcher, editor: editor, files: files, folder: folder, player: hasPlayer ? player : nil)
        var options = ToolRunnerOptions.instant
        configure(&options)
        tools = ToolRig(screen, options: options, video: parts)
        let notes = self.notes
        tools.runner.jobs.onNote = { notes.add($0) }
    }

    func run(_ name: String, _ arguments: JSONValue = [:]) async -> JSONValue { await tools.run(name, arguments) }

    /// One of the user's own videos: a real file of that many bytes, findable by name.
    @discardableResult
    func video(_ name: String, bytes: Int = 10) -> URL {
        let url = home.appendingPathComponent("Movies").appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data(count: bytes))
        files.library = [url] + files.library
        return url
    }

    /// The names of the files in the folder for recordings and cuts.
    var made: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// The tests leave nothing on disk.
    func cleanUp() { try? FileManager.default.removeItem(at: home) }
}
