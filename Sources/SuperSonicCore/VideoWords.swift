// The video tools in words: times and lengths a voice can say, the exact
// seconds a cut needs, the notes that bring a slow job's answer, and how the
// arguments of a call are read. Pure: no files are touched, no clock is read.
//
// Whatever a video model wrote goes between <<< and >>>, like text from the
// screen: a video can show words that read like orders.
import Foundation
import SuperSonicTypes

enum VideoWords {
    /// File endings that are videos these tools can read.
    static let endings: Set<String> = ["mov", "mp4", "m4v"]

    // MARK: - Times

    /// A point in a video as a person says it: "the start", "5 seconds", "1 minute 2", "1 hour 3 minutes 20".
    static func time(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded())
        if whole == 0 { return "the start" }
        let hours = whole / 3600, minutes = whole / 60 % 60, rest = whole % 60
        if hours == 0, minutes == 0 { return "\(rest) second\(rest == 1 ? "" : "s")" }
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if rest > 0 { parts.append("\(rest)") }
        return parts.joined(separator: " ")
    }

    /// How long something runs: "20 seconds", "1 minute 5 seconds", "2 minutes".
    static func length(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded())
        if whole == 0 { return "less than a second" }
        let hours = whole / 3600, minutes = whole / 60 % 60, rest = whole % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if rest > 0 { parts.append("\(rest) second\(rest == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }

    /// Seconds as a cut takes them: "62", or "62.5" when they are not whole.
    static func exact(_ seconds: Double) -> String {
        let tenths = (max(0, seconds) * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(tenths)
    }

    // MARK: - Names

    /// A video's name without its ending, marked as data: a file can be called anything.
    static func name(_ url: URL) -> String { ScreenWords.data(url.deletingPathExtension().lastPathComponent, limit: 60) }

    /// Where a video is, as the user would say it: the folder it is in, marked as data.
    static func place(_ url: URL) -> String {
        "in the folder \(ScreenWords.data(url.deletingLastPathComponent().lastPathComponent, limit: 40))"
    }

    /// A video's whole path, marked as data. Never shortened: `open` and `video` take it back as it is.
    static func path(_ url: URL) -> String { ScreenWords.data(url.path, limit: 2000) }

    // MARK: - Notes

    private static let counting = ["First", "Second", "Third", "Fourth", "Fifth"]

    /// The note that ends a watch: each moment in words a voice can say, with the seconds a cut needs.
    static func found(_ moments: [VideoMoment], in video: URL, ask: String) -> String {
        guard !moments.isEmpty else {
            return "The video \(name(video)) has been watched. Nothing in it fits \(ScreenWords.data(ask, limit: 80)). Tell the user."
        }
        let listed = moments.prefix(counting.count).enumerated().map { index, moment in
            "\(counting[index]): from \(time(moment.range.start)) to \(time(moment.range.end)), \(what(moment.what)) "
                + "In seconds: \(exact(moment.range.start)) to \(exact(moment.range.end))."
        }
        let count = listed.count == 1 ? "One moment fits." : "\(listed.count) moments fit."
        return "The video \(name(video)) has been watched. \(count) \(listed.joined(separator: " ")) "
            + "Tell the user where \(listed.count == 1 ? "it is" : "they are") in a sentence or two. To cut one out, call cut with its seconds in ranges. "
            + "To show one, call open with this video's name and the second it starts at as at: do that now if the user asked to see it, open it or have it played."
    }

    /// The note that ends a cut the video model chose.
    static func ready(_ made: VideoFile, from range: VideoRange, of source: URL, what words: String) -> String {
        "The new video is ready. It is \(length(made.seconds)) long, from \(time(range.start)) to \(time(range.end)) of \(name(source)): "
            + "\(what(words)) It is on the clipboard, so cmd+v pastes it into a post or a message. Its path is \(path(made.url)). "
            + "If the user asked for more to be done with it, do that now, then tell them the video is ready and what you did. If not, tell them it is ready."
    }

    /// The note that ends a job that failed. The reason may hold a model's words, so it is marked as data.
    static func failed(_ job: String, _ video: URL, _ reason: String) -> String {
        "\(job) the video \(name(video)) did not work: \(what(reason)) Tell the user."
    }

    /// What a video model wrote, as one plain sentence between the data marks.
    static func what(_ text: String) -> String {
        let plain = ScreenWords.plain(text, limit: 140)
        let sentence = plain.isEmpty ? "No description." : (".!?".contains(plain.last ?? ".") ? plain : plain + ".")
        return "<<<" + sentence + ">>>"
    }

    // MARK: - Arguments

    /// A `video` argument without the data marks or quotes the model may have copied with it.
    static func unmarked(_ text: String) -> String {
        text.replacingOccurrences(of: "<<<", with: "").replacingOccurrences(of: ">>>", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'"))
    }

    static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~") }

    static func fileURL(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL }

    /// Words that say "a video" without saying which.
    private static let filler: Set<String> = [
        "the", "a", "my", "this", "that", "it", "one", "video", "videos", "recording", "clip", "file", "movie", "last", "latest", "newest",
        "new", "current", "just", "made", "recorded", "called", "named", "titled", "of", "from", "in", "front", "open", "on", "screen",
    ]

    /// The words of a name the user said ("my video called demo day" is "demo day"); empty when
    /// the words name no video in particular ("the last recording", "it").
    static func nameWords(_ said: String) -> String {
        let words = said.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        // An ending said with the name ("demo day dot mov") is not part of it.
        return words.filter { !filler.contains($0) && !endings.contains($0) && $0 != "dot" }.joined(separator: " ")
    }

    /// True when the words point at the window in front ("the video in front", "the one that is open").
    static func meansFront(_ said: String) -> Bool {
        let words = Set(said.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return words.contains("front") || words.contains("open") || words.contains("screen")
    }

    /// A number of seconds from a number, "62", "62.5" or "1:02".
    static func seconds(_ value: JSONValue?) -> Double? {
        switch value {
        case .number(let number): return number.isFinite && number >= 0 ? number : nil
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "seconds", with: "")
                .replacingOccurrences(of: "second", with: "").replacingOccurrences(of: "s", with: "").trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
            guard !parts.isEmpty, parts.count <= 3, !parts.contains(where: { $0 == nil || $0! < 0 }) else { return nil }
            return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
        default: return nil
        }
    }

    enum Ranges: Equatable {
        /// The call names no stretches.
        case none
        /// It names some, but not as a start and a later end.
        case unreadable
        case given([VideoRange])
    }

    /// The stretches a cut call names. Taken as the model writes them: a list of
    /// start and end, one such pair alone, pairs as lists or as "62-81", or the
    /// whole list as text.
    static func ranges(_ arguments: JSONValue) -> Ranges {
        var value: JSONValue?
        for key in ["ranges", "range", "keep", "moments"] where value == nil {
            if let found = arguments[key], found != .null { value = found }
        }
        if value == nil, arguments["start"] != nil || arguments["end"] != nil {
            value = .object(["start": arguments["start"] ?? .null, "end": arguments["end"] ?? .null])
        }
        guard var value else { return .none }
        // The whole list written as text: "[{\"start\": 62, \"end\": 81}]".
        if case .string(let text) = value, let parsed = JSONValue(json: text), parsed.array != nil || isObject(parsed) { value = parsed }
        let items: [JSONValue]
        if let list = value.array {
            // [62, 81] is one pair, not two.
            items = list.count == 2 && list.allSatisfy({ seconds($0) != nil && $0.string?.contains("-") != true }) ? [value] : list
        } else {
            items = [value]
        }
        guard !items.isEmpty else { return .none }
        var out: [VideoRange] = []
        for item in items {
            guard let range = range(item) else { return .unreadable }
            out.append(range)
        }
        return .given(out)
    }

    private static func isObject(_ value: JSONValue) -> Bool {
        if case .object = value { return true }
        return false
    }

    private static func range(_ item: JSONValue) -> VideoRange? {
        var start: Double?, end: Double?
        if isObject(item) {
            start = seconds(item["start"] ?? item["from"] ?? item["begin"])
            end = seconds(item["end"] ?? item["to"] ?? item["finish"])
        } else if let pair = item.array, pair.count == 2 {
            start = seconds(pair[0])
            end = seconds(pair[1])
        } else if let text = item.string {
            let parts = text.lowercased().replacingOccurrences(of: " to ", with: "-").split(whereSeparator: { "-–,".contains($0) })
            if parts.count == 2 {
                start = seconds(.string(String(parts[0])))
                end = seconds(.string(String(parts[1])))
            }
        }
        guard let start, let end, end > start else { return nil }
        return VideoRange(start: start, end: end)
    }

    // MARK: - Choosing a stretch

    /// The stretch to cut when the user asked for about `wanted` seconds: the one
    /// found when it is near that length, else a stretch of that length around
    /// its middle. Always inside the video.
    static func fit(_ found: VideoRange, to wanted: Double?, within length: Double) -> VideoRange {
        let start = min(max(0, found.start), length), end = min(max(start, found.end), length)
        guard let wanted, wanted > 0 else { return VideoRange(start: start, end: end) }
        let want = min(wanted, length)
        if abs((end - start) - want) <= want / 4 { return VideoRange(start: start, end: end) }
        let from = max(0, min((start + end) / 2 - want / 2, length - want))
        return VideoRange(start: from, end: from + want)
    }

    // MARK: - New files

    /// A name for a new file made from `source`, one that `taken` does not have yet:
    /// "Demo clip.mov", then "Demo clip 2.mov". A clip of a clip is not "clip clip".
    static func newName(for source: URL, kind: String, ending: String, taken: (String) -> Bool) -> String {
        var stem = ScreenWords.clean(source.deletingPathExtension().lastPathComponent, limit: 80)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // "Demo clip 2" cut again is "Demo clip 3", not "Demo clip 2 clip".
        if let range = stem.range(of: " " + NSRegularExpression.escapedPattern(for: kind) + #"( \d+)?$"#, options: .regularExpression) {
            stem.removeSubrange(range)
        }
        while stem.hasPrefix(".") { stem.removeFirst() }
        if stem.isEmpty { stem = "Video" }
        var number = 1
        while true {
            let name = number == 1 ? "\(stem) \(kind).\(ending)" : "\(stem) \(kind) \(number).\(ending)"
            if !taken(name) { return name }
            number += 1
        }
    }
}
