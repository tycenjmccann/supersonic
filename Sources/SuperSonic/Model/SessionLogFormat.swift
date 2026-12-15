// What a session log looks like, as plain functions on text: the file's
// name, its heading, one line per thing that happened, how long texts are
// cut, and which old files go. Writing the file is SessionLog's job; this
// part can be checked without touching the disk.
//
// A log holds words only: what was said, what was done and when. Never
// sound, never pictures, and never the name of the AWS profile.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// One thing the agent did, as the agent itself reports it. The composition root makes these from
/// SuperSonicCore's trace, so nothing else in the app needs to know that module's types.
struct TraceLine: Sendable, Equatable {
    /// "heard", "said", "tool", "result", "note", "interrupted", "halted" or "info".
    let kind: String
    /// The tool's name, for "tool" and "result".
    var name = ""
    /// The words: what was heard or said, a tool's arguments as JSON, a tool's result as JSON. In full.
    let text: String
    /// How long a tool ran, for "result".
    var seconds: Double?
    /// When it happened (taken where it happened, not where it was written down).
    var at = Date()
}

enum SessionLogFormat {
    /// How many log files are kept. Older ones are removed when a new session starts.
    static let keep = 30
    /// The longest a tool's arguments and a tool's result are written out. A result can be a whole screen of text.
    static let argumentLimit = 600
    static let resultLimit = 1500

    // MARK: Files

    /// Named by when the session started, so sorting by name is sorting by time: "2026-12-15_09-41-07.log".
    /// `attempt` above 1 is for a second session started within the same second.
    static func fileName(started: Date, timeZone: TimeZone = .current, attempt: Int = 1) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: started) + (attempt > 1 ? "-\(attempt)" : "") + ".log"
    }

    /// True for a name this app gave a log. Nothing else in the folder is ever counted or removed.
    static func isLogFile(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(-\d+)?\.log$"#, options: .regularExpression) != nil
    }

    /// The app's own logs among some file names, newest first.
    static func newestFirst(_ names: [String]) -> [String] {
        // "-2" (same second, second session) sorts after the plain name once the extension is off.
        names.filter(isLogFile).sorted { $0.dropLast(4).compare($1.dropLast(4), options: .numeric) == .orderedDescending }
    }

    /// The files to remove so that only the newest `keep` logs stay.
    static func stale(among names: [String], keep: Int = keep) -> [String] {
        Array(newestFirst(names).dropFirst(max(0, keep)))
    }

    // MARK: Heading and ending

    struct Header: Equatable, Sendable {
        var started: Date
        var version: String
        var region: String
        var voiceModel: String
        var voice: String
        var visionModel: String
        /// The scripted stand-in was used instead of the real agent.
        var standIn = false
    }

    static func stamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return formatter.string(from: date)
    }

    static func header(_ header: Header, timeZone: TimeZone = .current) -> String {
        var lines = [
            "SuperSonic session log",
            "Started:       \(stamp(header.started, timeZone: timeZone))",
            "SuperSonic:    \(header.version)",
            "Region:        \(header.region)",
            "Voice model:   \(header.voiceModel)",
            "Voice:         \(header.voice)",
            "Vision model:  \(header.visionModel)",
        ]
        if header.standIn { lines.append("Agent:         the scripted stand-in (no AWS, no microphone, nothing done on the Mac)") }
        lines += [
            "Kept on this Mac only. Words and times; never sound, never pictures.",
            "",
            "  seconds  what      ",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static func footer(started: Date, ended: Date, reason: String, summary: String, timeZone: TimeZone = .current) -> String {
        var lines = [""]
        if !summary.isEmpty { lines += [summary, ""] }
        lines.append(String(format: "Ended:         %@ after %.1f s (%@)", stamp(ended, timeZone: timeZone), ended.timeIntervalSince(started), reason))
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Lines

    /// One thing that happened: seconds since the session started, what kind of thing, and the words. Always one line.
    static func line(at seconds: Double, _ kind: String, _ text: String) -> String {
        String(format: "%9.3f  ", max(0, seconds)) + kind.padding(toLength: 10, withPad: " ", startingAt: 0) + oneLine(text) + "\n"
    }

    /// Line breaks inside a text would break "one line per thing": they become spaces.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// A long text cut to `limit` characters, saying how much was left out.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + " … (cut: \(text.count - limit) more characters)"
    }

    /// What changed between two statuses the app showed, as log entries. Levels are never logged.
    static func changes(from old: AgentStatus, to new: AgentStatus) -> [(kind: String, text: String)] {
        var entries: [(kind: String, text: String)] = []
        if new.phase != old.phase { entries.append(("phase", new.phase.rawValue)) }
        if (new.doing != old.doing || new.target != old.target), !new.doing.isEmpty {
            entries.append(("doing", new.doing + (new.target.map { " at " + rectangle($0) } ?? "")))
        }
        if new.notice != old.notice, let notice = new.notice, !notice.isEmpty { entries.append(("notice", notice)) }
        // A failure is written whole, however long: it is the line most worth having.
        if new.error != old.error, let error = new.error, !error.isEmpty { entries.append(("error", error)) }
        if new.muted != old.muted { entries.append(("mute", new.muted ? "on: the microphone is muted" : "off: the microphone is live")) }
        return entries
    }

    /// One thing the agent reported, as a log entry.
    static func entry(for trace: TraceLine) -> (kind: String, text: String) {
        switch trace.kind {
        case "heard": return ("you", trace.text)
        case "said": return ("said", trace.text)
        case "tool": return ("tool", trace.name + " " + cut(trace.text, to: argumentLimit))
        case "result":
            let took = trace.seconds.map { String(format: " took %.2f s", $0) } ?? ""
            return ("result", trace.name + took + ": " + cut(trace.text, to: resultLimit))
        case "interrupted": return ("interrupt", "the user talked over it and the speaker was emptied")
        case "halted": return ("halted", "everything in progress was stopped")
        default: return (trace.kind, trace.text)
        }
    }

    /// A place on screen, in the contract's coordinates (points from the top left of the primary display).
    static func rectangle(_ rect: CGRect) -> String {
        String(format: "%.0f,%.0f %.0fx%.0f", rect.minX, rect.minY, rect.width, rect.height)
    }
}
