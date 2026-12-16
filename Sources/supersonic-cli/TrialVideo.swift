// --trial: pretend video parts, so the video tools can be tried against the
// live voice model. Nothing is recorded, watched or cut: files are empty, in
// a folder of the run's own under the temporary directory, and the "video
// model" takes a few seconds and always finds the same moments. The clipboard
// is the pretend Mac's, never the real one.
import Foundation
import SuperSonicTypes

final class TrialVideo: @unchecked Sendable {
    let home: URL
    let parts: VideoParts
    private let state = State()

    final class State: @unchecked Sendable {
        let lock = NSLock()
        var recording = false
        var recordings = 0
        var folder: URL?
        var finds = 0
        var working = 0
        var asks: [String] = []
        var cuts: [(file: String, ranges: [VideoRange])] = []
        var copied: [String] = []
        var front: URL?
        var library: [URL] = []
        var plays: [(file: String, at: Double)] = []
    }

    /// `jobSeconds`: how long the pretend video model takes over one video.
    init(mac: TrialMac, jobSeconds: Double, front: String?) {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("supersonic-trial-" + UUID().uuidString).standardizedFileURL
        let movies = home.appendingPathComponent("Movies")
        try? FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        // The user's own videos, made up.
        for name in ["Demo day.mov", "Team offsite.mp4", "Launch teaser.mov", "Launch full.mov", "Product tour.mov"] {
            let url = movies.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: Data(count: 16))
            state.library.append(url)
        }
        state.front = front.map { movies.appendingPathComponent($0) }
        parts = VideoParts(
            recorder: Recorder(state: state), watcher: Watcher(state: state, seconds: jobSeconds), editor: Editor(state: state),
            files: Files(state: state, mac: mac), folder: home.appendingPathComponent("SuperSonic"), player: Player(state: state))
    }

    /// How many videos the pretend video model has been given: one for each background job.
    var jobsStarted: Int { state.lock.withLock { state.finds } }
    /// True while it is watching or a file is being made.
    var busy: Bool { state.lock.withLock { state.working > 0 } }
    var isRecording: Bool { state.lock.withLock { state.recording } }
    var recordings: Int { state.lock.withLock { state.recordings } }
    /// What the pretend video model was asked, in order.
    var asks: [String] { state.lock.withLock { state.asks } }
    /// Every cut made: the file it was made from and the stretches kept.
    var cuts: [(file: String, ranges: [VideoRange])] { state.lock.withLock { state.cuts } }
    var copied: [String] { state.lock.withLock { state.copied } }
    /// Every video the pretend player was asked to play, and from which second.
    var plays: [(file: String, at: Double)] { state.lock.withLock { state.plays } }

    func cleanUp() { try? FileManager.default.removeItem(at: home) }

    final class Recorder: ScreenRecording, @unchecked Sendable {
        let state: State
        init(state: State) { self.state = state }
        var isRecording: Bool { state.lock.withLock { state.recording } }

        func start(in folder: URL) async throws {
            try state.lock.withLock {
                if state.recording { throw VideoError("A recording is already running.") }
                state.recording = true
                state.folder = folder
            }
        }

        func stop() async throws -> VideoFile {
            let file = try state.lock.withLock { () -> URL in
                guard state.recording, let folder = state.folder else { throw VideoError("Nothing is being recorded.") }
                state.recording = false
                state.recordings += 1
                return folder.appendingPathComponent("Screen recording \(state.recordings).mov")
            }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: Data(count: 16))
            return VideoFile(url: file, seconds: 95)
        }
    }

    struct Watcher: VideoWatching {
        let state: State
        let seconds: Double
        var byteLimit: Int { 25_000_000 }

        func find(_ ask: String, in video: URL, atMost count: Int) async throws -> [VideoMoment] {
            state.lock.withLock {
                state.finds += 1
                state.working += 1
                state.asks.append(ask)
            }
            defer { state.lock.withLock { state.working -= 1 } }
            try await Task.sleep(for: .seconds(seconds))
            // One best stretch for a cut; one moment for a question.
            if count == 1 { return [VideoMoment(range: VideoRange(start: 41, end: 61), what: "The search is run and the three results appear.")] }
            return [VideoMoment(range: VideoRange(start: 62, end: 81), what: "The settings window opens and the options are changed.")]
        }
    }

    struct Editor: VideoEditing {
        let state: State

        func seconds(of video: URL) async throws -> Double { 95 }

        func cut(_ video: URL, keeping ranges: [VideoRange], to output: URL) async throws -> VideoFile {
            state.lock.withLock { state.working += 1 }
            defer { state.lock.withLock { state.working -= 1 } }
            try await Task.sleep(for: .milliseconds(400))
            guard FileManager.default.createFile(atPath: output.path, contents: Data(count: 16)) else { throw VideoError("The new video could not be written.") }
            state.lock.withLock { state.cuts.append((video.lastPathComponent, ranges)) }
            return VideoFile(url: output, seconds: ranges.reduce(0) { $0 + $1.length })
        }

        func shrink(_ video: URL, under byteLimit: Int, to output: URL) async throws -> VideoFile {
            FileManager.default.createFile(atPath: output.path, contents: Data(count: 16))
            return VideoFile(url: output, seconds: 95)
        }
    }

    struct Files: MacFiles {
        let state: State
        let mac: TrialMac

        func frontDocument() async -> URL? { state.lock.withLock { state.front } }

        func copyToClipboard(_ file: URL) async {
            state.lock.withLock { state.copied.append(file.lastPathComponent) }
            mac.copied(file.lastPathComponent)
        }

        func videos(named words: String) async -> [URL] {
            let wanted = words.lowercased().split(separator: " ")
            return state.lock.withLock { state.library.filter { url in wanted.allSatisfy { url.lastPathComponent.lowercased().contains($0) } } }
        }

        func videos(like words: String) async -> [URL] { state.lock.withLock { state.library } }
    }

    struct Player: VideoPlaying {
        let state: State

        func play(_ video: URL, at seconds: Double) async throws -> Double {
            state.lock.withLock { state.plays.append((video.lastPathComponent, seconds)) }
            return seconds
        }
    }
}
