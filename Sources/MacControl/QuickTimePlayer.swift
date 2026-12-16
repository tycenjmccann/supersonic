// Opening a video at a moment and playing it from there, in QuickTime Player.
//
// QuickTime Player has no shortcut and no field for "go to 24 seconds", and
// its playback controls are not in the Accessibility tree unless the pointer
// is over the window. Seen live: asked to play a video from a moment it had
// found, the voice model opened the file, typed "24" and Return into the
// player and pressed play, from the start. So the player is asked by Apple
// event, which it answers exactly: open this file, move to this second, play.
//
// macOS asks the user once whether SuperSonic may control QuickTime Player.
import AppKit
import Foundation
import SuperSonicTypes

public struct QuickTimePlayer: VideoPlaying {
    public static let bundleID = "com.apple.QuickTimePlayerX"
    public static let notAllowed =
        "SuperSonic is not allowed to control QuickTime Player yet. Allow it in System Settings, under Privacy and Security, Automation."
    public static let waiting =
        "macOS is asking whether SuperSonic may control QuickTime Player. Click Allow on that message, then ask again."

    /// The longest to wait for the player, which includes the user answering macOS the first time.
    let patience: TimeInterval

    public init(patience: TimeInterval = 20) { self.patience = patience }

    /// The file and the moment go in as arguments, never as part of the script: a file
    /// can be called anything. Times cross in whole milliseconds, so no decimal mark is read.
    static let script = """
        on run argv
            set thePath to item 1 of argv
            set theStart to ((item 2 of argv) as integer) / 1000
            tell application id "\(bundleID)"
                activate
                set theMovie to open POSIX file thePath
                -- A movie that has just opened cannot be moved yet.
                repeat 60 times
                    try
                        if (duration of theMovie) > 0 then exit repeat
                    end try
                    delay 0.05
                end repeat
                set theLength to duration of theMovie
                if theStart > theLength - 0.5 then set theStart to 0
                set current time of theMovie to theStart
                play theMovie
                return (round ((current time of theMovie) * 1000)) as text
            end tell
        end run
        """

    /// Makes macOS ask, if it has not yet, whether SuperSonic may control QuickTime Player, and
    /// waits for the answer: so the question comes at a quiet moment and not in the middle of a
    /// request. True when it is allowed. QuickTime Player is opened for it, in the background.
    public static func askToControl(patience: TimeInterval = 180) async -> Bool {
        let script = "tell application id \"\(bundleID)\" to count documents"
        let (status, _, _) = await run("/usr/bin/osascript", ["-e", script], input: "", limit: patience)
        return status == 0
    }

    public func play(_ video: URL, at seconds: Double) async throws -> Double {
        let milliseconds = String(Int((max(0, seconds) * 1000).rounded()))
        let (status, out, problem) = await Self.run("/usr/bin/osascript", ["-", video.path, milliseconds], input: Self.script, limit: patience)
        guard let status else { throw VideoError(Self.waiting) }
        guard status == 0 else { throw VideoError(Self.reason(problem)) }
        guard let reached = Double(out.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw VideoError("QuickTime Player did not say where the video is.")
        }
        return reached / 1000
    }

    /// What went wrong, in plain words, from what the script runner printed.
    static func reason(_ problem: String) -> String {
        if problem.contains("-1743") || problem.lowercased().contains("not authorized") { return notAllowed }
        if problem.contains("-1712") { return waiting }
        return "QuickTime Player could not open the video or move it."
    }

    /// Runs a tool with text on its input. The exit status is nil when it was still running after `limit` and was ended.
    static func run(_ tool: String, _ arguments: [String], input: String, limit: TimeInterval) async -> (status: Int32?, out: String, problem: String) {
        await Background.run {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            do { try process.run() } catch { return (1, "", "The script runner could not be started.") }
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
            guard done.wait(timeout: .now() + limit) == .success else {
                process.terminate()
                return (nil, "", "")
            }
            let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let problem = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (process.terminationStatus, out, problem)
        }
    }
}
