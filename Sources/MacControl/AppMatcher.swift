// Finding the app a person means by a spoken name: "chrome", "vs code",
// "system settings", "text edit". Pure, so tests give it a made-up list.
import Foundation

struct AppCandidate: Equatable {
    /// The name shown in Finder, without ".app".
    let name: String
    /// Other names it answers to (its bundle name, its localised name).
    var otherNames: [String] = []
    var bundleID = ""
    var path = ""
    /// 0 for the main Applications folders, more for places people rarely mean.
    var placeRank = 0
}

enum AppMatch: Equatable {
    case found(AppCandidate)
    /// Nothing fits; `closest` is the nearest name, if any is worth saying.
    case none(closest: String?)
}

enum AppMatcher {
    /// Names people say that are not the app's own name.
    static let spokenNames: [String: [String]] = [
        "system preferences": ["System Settings"],
        "preferences": ["System Settings"],
        "settings": ["System Settings"],
        "imessage": ["Messages"],
        "itunes": ["Music"],
        "vs code": ["Visual Studio Code", "Code"],
        "vscode": ["Visual Studio Code", "Code"],
    ]

    static func find(_ spoken: String, in apps: [AppCandidate]) -> AppMatch {
        let query = normalise(spoken)
        if query.isEmpty { return .none(closest: nil) }
        var best: (app: AppCandidate, score: Int)?
        let aliases = (spokenNames[query] ?? []).map(normalise)
        for app in apps {
            var s = 0
            for name in [app.name] + app.otherNames {
                let n = normalise(name)
                s = max(s, aliases.contains(n) ? 98 : score(query: query, name: n))
            }
            guard s > 0 else { continue }
            if let b = best {
                let better = s > b.score
                    || (s == b.score && app.placeRank < b.app.placeRank)
                    || (s == b.score && app.placeRank == b.app.placeRank && app.name.count < b.app.name.count)
                if better { best = (app, s) }
            } else {
                best = (app, s)
            }
        }
        if let best, best.score >= 40 { return .found(best.app) }
        return .none(closest: closest(to: query, in: apps))
    }

    /// Lowercase, no accents, no punctuation, single spaces, and without the
    /// filler people add ("the calculator app").
    static func normalise(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var words = folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        if words.count > 1, words.first == "the" { words.removeFirst() }
        if words.count > 1, let last = words.last, last == "app" || last == "application" { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// 0 to 100: how well a spoken name fits an app's name (both normalised).
    static func score(query: String, name: String) -> Int {
        let q = query.replacingOccurrences(of: " ", with: "")
        let n = name.replacingOccurrences(of: " ", with: "")
        if q.isEmpty || n.isEmpty { return 0 }
        if q == n { return 100 }
        let words = name.split(separator: " ").map(String.init)
        // "vs code" for "visual studio code": leading words said as their initials.
        // Or all of them: "fcp" for "final cut pro".
        if words.count >= 2 {
            for k in 1...words.count {
                let initials = words.prefix(k).compactMap { $0.first }.map(String.init).joined()
                if initials + words.dropFirst(k).joined() == q { return 92 }
            }
        }
        // "chrome" for "google chrome", "power point" for "microsoft powerpoint": some of its words, in order.
        for start in 0..<words.count {
            var run = ""
            for end in start..<words.count {
                run += words[end]
                if run == q { return 90 - min(9, words.count - (end - start + 1)) }
            }
        }
        // "photo" for "photos": the name bar its last letter beats a longer name that merely has the word.
        if q.count >= 3, n.hasPrefix(q), n.count - q.count == 1 { return 91 }
        if q.count >= 3, n.hasPrefix(q) { return 80 - min(9, (n.count - q.count) / 3) }
        if q.count >= 3, words.contains(where: { $0.hasPrefix(q) }) { return 70 }
        if q.count >= 4, n.contains(q) { return 60 }
        // Misheard or misspelt: a letter or two off the whole name or one of its words.
        let allowed = q.count <= 4 ? 1 : q.count <= 8 ? 2 : 3
        let distance = ([n] + words).map { editDistance(q, $0) }.min() ?? Int.max
        if distance <= allowed { return 55 - 5 * distance }
        return 0
    }

    /// The name nearest to the query, or nil when even the nearest is far off.
    static func closest(to query: String, in apps: [AppCandidate]) -> String? {
        let q = query.replacingOccurrences(of: " ", with: "")
        var best: (name: String, distance: Int)?
        for app in apps {
            let n = normalise(app.name)
            let d = ([n.replacingOccurrences(of: " ", with: "")] + n.split(separator: " ").map(String.init)).map { editDistance(q, $0) }.min() ?? Int.max
            if best == nil || d < best!.distance || (d == best!.distance && app.name.count < best!.name.count) {
                best = (app.name, d)
            }
        }
        guard let best, best.distance <= max(2, q.count / 2) else { return nil }
        return best.name
    }

    /// How many single-letter changes turn one word into the other.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let (x, y) = (Array(a), Array(b))
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]
            row[0] = i
            for j in 1...y.count {
                let old = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = old
            }
        }
        return row[y.count]
    }
}
