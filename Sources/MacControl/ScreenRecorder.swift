// Records the display the frontmost window is on to an .mp4 (H.264), with the
// Mac's sound, SuperSonic's own voice included, and the microphone when macOS
// already allows it. Everything on that display is recorded as the viewer
// sees it, SuperSonic's own windows too.
//
// macOS writes the file itself, outside this process. So a recording that is
// never stopped still ends as a finished file a second or two later: when the
// recorder goes away the capture ends with it, and when the app quits or is
// killed macOS closes the file. Nothing here has to run for that.
import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit
import SuperSonicTypes

extension VideoError {
    static let screenRecordingOff = VideoError(
        "Screen Recording permission is off. Turn it on in System Settings, under Privacy and Security, Screen Recording, then try again.")
    static let alreadyRecording = VideoError("A recording is already running. Stop it before starting another.")
    static let notRecording = VideoError("Nothing is being recorded. Start a recording first.")
    static let needsNewerMac = VideoError("Recording the screen needs macOS 15 or later.")
    static let noDisplay = VideoError("There is no display to record.")

    static func cannotStart(_ why: Error?) -> VideoError {
        VideoError("The recording could not start\(why.map { ": \($0.localizedDescription)" } ?? ".")")
    }

    static func notSaved(_ why: Error?) -> VideoError {
        VideoError("The recording could not be saved\(why.map { ": \($0.localizedDescription)" } ?? ".")")
    }
}

public final class ScreenRecorder: ScreenRecording, @unchecked Sendable {
    /// How long macOS may take to begin a recording, and to finish its file.
    static let startWait: TimeInterval = 5
    static let finishWait: TimeInterval = 10

    private enum State {
        case idle, starting
        case recording(Running)
    }

    /// A recording in progress: its file, and how to end it.
    private struct Running {
        let url: URL
        /// Stops the capture and waits for macOS to finish the file. Returns what went wrong, if anything did.
        let finish: () async -> Error?
    }

    private let lock = NSLock()
    private var state = State.idle
    private let screenAllowed: () -> Bool
    private let microphoneAllowed: () -> Bool

    public convenience init() {
        self.init(screenAllowed: { CGPreflightScreenCaptureAccess() },
                  microphoneAllowed: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized })
    }

    /// For tests: the Mac's answers about permissions can be made up. Neither question brings up a dialog.
    init(screenAllowed: @escaping () -> Bool, microphoneAllowed: @escaping () -> Bool) {
        self.screenAllowed = screenAllowed
        self.microphoneAllowed = microphoneAllowed
    }

    /// True from a successful `start` until `stop`, also when macOS ended the capture
    /// early (the display was unplugged, or the user stopped it from the menu bar):
    /// `stop` still returns what was recorded.
    public var isRecording: Bool {
        lock.withLock { if case .recording = state { return true } else { return false } }
    }

    public func start(in folder: URL) async throws {
        guard #available(macOS 15.0, *) else { throw VideoError.needsNewerMac }
        let free = lock.withLock { () -> Bool in
            guard case .idle = state else { return false }
            state = .starting
            return true
        }
        guard free else { throw VideoError.alreadyRecording }
        do {
            guard screenAllowed() else { throw VideoError.screenRecordingOff }
            let window = await Background.run { FrontWindow.frame() }
            guard let plan = RecordingPlan.make(window: window, displays: ScreenCapture.displays(), microphone: microphoneAllowed()) else {
                throw VideoError.noDisplay
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw VideoError("The folder for recordings could not be made: \(error.localizedDescription)")
            }
            let running = try await Self.begin(plan, to: RecordingPlan.file(in: folder, at: Date()))
            lock.withLock { state = .recording(running) }
        } catch {
            lock.withLock { state = .idle }
            throw error
        }
    }

    public func stop() async throws -> VideoFile {
        let running = lock.withLock { () -> Running? in
            guard case .recording(let running) = state else { return nil }
            state = .idle
            return running
        }
        guard let running else { throw VideoError.notRecording }
        let failure = await running.finish()
        // The file says how long it runs. A recording macOS cut short is still returned.
        guard let seconds = try? await AVURLAsset(url: running.url).load(.duration).seconds, seconds > 0 else {
            throw VideoError.notSaved(failure)
        }
        return VideoFile(url: running.url, seconds: seconds)
    }

    @available(macOS 15.0, *)
    private static func begin(_ plan: RecordingPlan, to url: URL) async throws -> Running {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw VideoError.screenRecordingOff
        }
        guard let screen = content.displays.first(where: { $0.displayID == plan.display }) else { throw VideoError.noDisplay }

        let watcher = RecordingWatcher()
        let stream = SCStream(filter: SCContentFilter(display: screen, excludingWindows: []),
                              configuration: plan.configuration, delegate: watcher)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.videoCodecType = .h264
        settings.outputFileType = .mp4
        let output = SCRecordingOutput(configuration: settings, delegate: watcher)
        do {
            try stream.addRecordingOutput(output)
            try await stream.startCapture()
        } catch {
            throw VideoError.cannotStart(error)
        }
        // The capture starts before the file does. Wait until macOS says it is writing.
        await watcher.wait(upTo: startWait) { $0.started || $0.ended || $0.failure != nil }
        let begun = watcher.now
        guard begun.started, !begun.ended, begun.failure == nil else {
            try? await stream.stopCapture()
            throw VideoError.cannotStart(begun.failure)
        }
        return Running(url: url) {
            // The capture stops at once; the file is finished a moment later.
            try? await stream.stopCapture()
            await watcher.wait(upTo: finishWait) { $0.ended }
            return withExtendedLifetime(output) { watcher.now.failure }
        }
    }
}

/// Hears from macOS how a recording is going.
@available(macOS 15.0, *)
private final class RecordingWatcher: NSObject, SCRecordingOutputDelegate, SCStreamDelegate, @unchecked Sendable {
    struct Progress {
        var started = false
        /// The file is finished, or will never be.
        var ended = false
        var failure: Error?
    }

    private let lock = NSLock()
    private var progress = Progress()

    var now: Progress { lock.withLock { progress } }

    /// Looks every 10 ms until `done` says yes or the time is up. Cancelling the caller
    /// does not cut the wait short: a file being finished is worth waiting for.
    func wait(upTo seconds: TimeInterval, until done: (Progress) -> Bool) async {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !done(now), ProcessInfo.processInfo.systemUptime < deadline {
            await Task.detached { try? await Task.sleep(nanoseconds: 10_000_000) }.value
        }
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        lock.withLock { progress.started = true }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        lock.withLock { progress.ended = true }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        lock.withLock {
            progress.ended = true
            progress.failure = error
        }
    }

    /// macOS stopped the capture itself. Only the reason is kept: `stop` finds out what was saved.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { progress.failure = progress.failure ?? error }
    }
}
