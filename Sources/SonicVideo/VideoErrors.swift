// Every failure this module reports, in one place and in plain words: the
// voice model reads these out, so they say what went wrong and what to do.
import Foundation
import SuperSonicTypes

extension VideoError {
    static let nothingAsked = VideoError("No stretch of the video was given to keep")

    static func missing(_ name: String) -> VideoError { VideoError("There is no file named '\(name)'") }
    static func notAVideo(_ name: String) -> VideoError { VideoError("'\(name)' is not a video") }

    static func exists(_ name: String) -> VideoError {
        VideoError("There is already a file named '\(name)'. Choose another name")
    }

    static func nothingLeft(seconds: Double) -> VideoError {
        VideoError("None of those times are in the video. It is \(Words.length(seconds)) long")
    }

    static func tooLong(seconds: Double, fits: Double, byteLimit: Int) -> VideoError {
        VideoError("The video is \(Words.length(seconds)) long. About \(Words.length(fits)) is the most that fits in "
            + "\(Words.size(byteLimit)) and can still be read. Cut it shorter first")
    }

    static func failed(_ doing: String, _ error: Error?) -> VideoError {
        if let error { return VideoError("Could not \(doing): \(error.localizedDescription)") }
        return VideoError("Could not \(doing)")
    }
}

/// Lengths and sizes as a person says them.
enum Words {
    /// "12 seconds", "4 minutes 30 seconds", "1 hour 5 minutes". Whole seconds, rounded down,
    /// so a length that is said to fit does fit.
    static func length(_ seconds: Double) -> String {
        if seconds < 10 {
            let tenths = (max(0, seconds) * 10).rounded(.down) / 10
            return tenths == tenths.rounded() ? count(Int(tenths), "second") : "\(tenths) seconds"
        }
        let whole = Int(seconds)
        let hours = whole / 3600, minutes = whole % 3600 / 60, rest = whole % 60
        if hours > 0 { return join(count(hours, "hour"), minutes > 0 ? count(minutes, "minute") : nil) }
        if minutes > 0 { return join(count(minutes, "minute"), rest > 0 ? count(rest, "second") : nil) }
        return count(rest, "second")
    }

    /// "20 MB", "18.9 MB", "40 KB".
    static func size(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return "\(tidy(Double(bytes) / 1_000_000)) MB" }
        if bytes >= 1000 { return "\(tidy(Double(bytes) / 1000)) KB" }
        return count(bytes, "byte")
    }

    private static func count(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
    private static func join(_ first: String, _ second: String?) -> String { second.map { "\(first) \($0)" } ?? first }

    private static func tidy(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
    }
}
