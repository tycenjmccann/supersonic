// Finds the thing on screen a person described in words. A pure function of
// the words and one snapshot: no model, no clock, no Mac. The dispatcher uses
// a clear winner, hands a near tie back to the voice model to ask about, and
// falls back to a picture only when nothing here matches.
import CoreGraphics
import Foundation
import SuperSonicTypes

public struct TargetMatch: Sendable, Equatable {
    public let element: ScreenElement
    /// 0 to about 1.3. Above `TargetFinder.threshold` is a match.
    public let score: Double

    public init(element: ScreenElement, score: Double) {
        self.element = element
        self.score = score
    }
}

public enum TargetChoice: Sendable, Equatable {
    /// One thing clearly meant.
    case one(TargetMatch)
    /// Two or three things that fit about equally, best first.
    case several([TargetMatch])
    /// Nothing fits. The text says why in plain words.
    case none(String)
}

/// What the caller will do with the thing: it changes which matches are sensible.
public enum TargetPurpose: Sendable {
    case press, type, any
}

public enum TargetFinder {
    /// Below this a candidate is not a match at all.
    public static let threshold = 0.55
    /// A runner-up this close to the best makes it a near tie.
    public static let margin = 0.12

    /// Every plausible match, best first.
    public static func rank(_ words: String, in snapshot: ScreenSnapshot, for purpose: TargetPurpose = .press) -> [TargetMatch] {
        rank(TargetQuery(words), in: snapshot, for: purpose)
    }

    /// The decision: one thing, a near tie, or nothing.
    public static func choose(_ words: String, in snapshot: ScreenSnapshot, for purpose: TargetPurpose = .press) -> TargetChoice {
        let query = TargetQuery(words)
        if query.isEmpty { return .none("That does not say which thing.") }
        let ranked = rank(query, in: snapshot, for: purpose)
        guard let best = ranked.first, best.score >= threshold else {
            if let handle = query.handle { return .none("There is no \(handle) on screen now.") }
            if let n = query.ordinal, n > 1 { return .none("There are not that many of them on screen.") }
            return .none("Nothing on screen matches that.")
        }
        let close = ranked.prefix(3).filter { $0.score >= threshold && $0.score >= best.score - margin }
        return close.count == 1 ? .one(best) : .several(Array(close))
    }

    public static func rank(_ query: TargetQuery, in snapshot: ScreenSnapshot, for purpose: TargetPurpose = .press) -> [TargetMatch] {
        if let handle = query.handle {
            return snapshot.elements.filter { $0.id.lowercased() == handle }.prefix(1).map { TargetMatch(element: $0, score: 1) }
        }
        // Things with no size are not on screen.
        let visible = snapshot.elements.filter { $0.frame.width >= 1 && $0.frame.height >= 1 }
        let window = snapshot.windowFrame.isEmpty ? visible.reduce(CGRect.null) { $0.union($1.frame) } : snapshot.windowFrame
        var query = query

        // Names made of counting words and kind words: "First name", "Delete
        // Photo", "Last name field". When something is really called what was
        // said, that is what was meant.
        for phrase in [query.allWords, query.allButNoun] where !phrase.isEmpty && phrase != query.words {
            guard visible.contains(where: { nameScore(phrase, $0) >= 0.9 }) else { continue }
            if phrase == query.allWords {
                query.family = nil
                query.looseItem = false
            }
            query.ordinal = nil
            query.words = phrase
            break
        }
        // A lone noun ("message", "title") is a name if something is called
        // exactly that, and a kind of thing otherwise.
        if let name = query.nounAsName {
            var named = query
            named.family = nil
            named.looseItem = false
            named.words = [name]
            let hits = score(named, visible, window, purpose)
            if let best = hits.first, nameScore(named.words, best.element) >= 0.8 { return hits }
        }

        if let n = query.ordinal {
            let pool: [ScreenElement]
            if !query.words.isEmpty {
                pool = readingOrder(score(query, visible, window, purpose).filter { $0.score >= threshold }.map(\.element))
            } else if query.family == nil || query.looseItem {
                pool = bestList(visible.filter { query.region.isEmpty || inRegion($0.frame, query.region, window) }, window)
            } else {
                pool = readingOrder(members(of: query, visible, window))
            }
            let index = n > 0 ? n - 1 : pool.count + n
            guard pool.indices.contains(index) else { return [] }
            return [TargetMatch(element: pool[index], score: 1)]
        }
        if query.words.isEmpty {
            // Only a kind of thing: "the link", "the text field", "the result".
            var pool = members(of: query, visible, window)
            if pool.isEmpty, query.looseItem {
                pool = bestList(visible.filter { query.region.isEmpty || inRegion($0.frame, query.region, window) }, window)
            }
            return readingOrder(pool).map { element in
                var value = 0.9
                if purpose == .type { value += element.canType ? 0.1 : -0.4 }
                // "The field" most likely means the one with the cursor.
                if element.focused { value += 0.15 }
                if !element.enabled { value -= 0.3 }
                return TargetMatch(element: element, score: value)
            }.sorted { $0.score > $1.score }
        }
        return score(query, visible, window, purpose)
    }

    // MARK: - Scoring by name

    /// How well the words name this element, 0 to 1, before role, place and purpose.
    static func nameScore(_ words: [String], _ element: ScreenElement) -> Double {
        guard !words.isEmpty else { return 0 }
        let name = TargetWords.canonicalTokens(element.label)
        let value = TargetWords.canonicalTokens(String(element.value.prefix(300)))
        let role = TargetWords.canonicalTokens(element.role)
        // A thing with no name is known by its content.
        let primary = name.isEmpty ? value : name
        if !primary.isEmpty, primary == words { return 1 }
        var covered = 0.0
        var used = Set<Int>()
        for word in words {
            var best = 0.0
            var bestAt: Int?
            for (index, token) in primary.enumerated() {
                let s = similarity(word, token)
                if s > best {
                    best = s
                    bestAt = index
                }
            }
            if best < 0.6 {
                // The role's own words ("close button"), and for a named thing its content, count for less.
                let viaRole = role.map { similarity(word, $0) }.max() ?? 0
                let viaValue = name.isEmpty ? 0 : (value.map { similarity(word, $0) }.max() ?? 0)
                let other = max(viaRole, viaValue) * 0.7
                if other > best {
                    best = other
                    bestAt = nil
                }
            }
            covered += best
            if let bestAt, best >= 0.6 { used.insert(bestAt) }
        }
        let coverage = covered / Double(words.count)
        guard coverage > 0 else { return 0 }
        // "Send" should beat "Send Later" for the word "send".
        let precision = primary.isEmpty ? 0.5 : Double(used.count) / Double(primary.count)
        return pow(coverage, 1.5) * (0.65 + 0.35 * precision)
    }

    /// How alike two words are: 1 the same, 0 unrelated.
    static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        // Numbers are the same or they are not: 1 is not 12.
        if a.allSatisfy(\.isNumber) || b.allSatisfy(\.isNumber) { return 0 }
        let short = min(a.count, b.count)
        if short >= 3, a.hasPrefix(b) || b.hasPrefix(a) { return 0.85 }  // result/results, info/information
        if short >= 4, abs(a.count - b.count) <= 1, editDistance(a, b, limit: 1) <= 1 { return 0.8 }  // a misheard letter
        if short >= 7, abs(a.count - b.count) <= 2, editDistance(a, b, limit: 2) <= 2 { return 0.7 }
        if short >= 4, a.contains(b) || b.contains(a) { return 0.6 }  // edit in textedit
        // A name written as it sounded: tait for Tate. Weak: it only counts beside words that match well.
        if short >= 4, a.prefix(2) == b.prefix(2), abs(a.count - b.count) <= 1, editDistance(a, b, limit: 2) <= 2 { return 0.6 }
        return 0
    }

    private static func score(_ query: TargetQuery, _ elements: [ScreenElement], _ window: CGRect, _ purpose: TargetPurpose) -> [TargetMatch] {
        var matches: [TargetMatch] = []
        for element in elements {
            var value = nameScore(query.words, element)
            guard value > 0 else { continue }
            if let family = query.family, !query.looseItem {
                value += family.contains(role: element.role) ? 0.15 : -0.2
            }
            if !query.region.isEmpty { value += inRegion(element.frame, query.region, window) ? 0.1 : -0.25 }
            switch purpose {
            // Asked to press "search", the Search button is meant before the Search field or a label.
            case .press: if element.canPress { value += 0.15 }
            case .type: value += element.canType ? 0.1 : -0.4
            case .any: break
            }
            if !element.enabled, purpose != .any { value -= 0.3 }
            if value > 0.3 { matches.append(TargetMatch(element: element, score: value)) }
        }
        // Stable: equal scores stay in reading order.
        let order = Dictionary(uniqueKeysWithValues: readingOrder(matches.map(\.element)).enumerated().map { ($1.id, $0) })
        matches.sort { a, b in
            a.score != b.score ? a.score > b.score : (order[a.element.id] ?? 0) < (order[b.element.id] ?? 0)
        }
        return withoutDoubles(matches, purpose)
    }

    /// A button and the text inside it are one thing to a person. Keep the
    /// one that can be acted on.
    private static func withoutDoubles(_ matches: [TargetMatch], _ purpose: TargetPurpose) -> [TargetMatch] {
        var kept: [TargetMatch] = []
        for match in matches {
            let name = TargetWords.canonicalTokens(match.element.label.isEmpty ? match.element.value : match.element.label)
            if let at = kept.firstIndex(where: { other in
                let otherName = TargetWords.canonicalTokens(other.element.label.isEmpty ? other.element.value : other.element.label)
                guard otherName == name else { return false }
                let a = other.element.frame.insetBy(dx: -2, dy: -2), b = match.element.frame.insetBy(dx: -2, dy: -2)
                return a.contains(match.element.frame) || b.contains(other.element.frame)
            }) {
                let other = kept[at]
                let usable: (ScreenElement) -> Bool = { purpose == .type ? $0.canType : $0.canPress }
                if usable(match.element), !usable(other.element) {
                    kept[at] = TargetMatch(element: match.element, score: max(match.score, other.score))
                }
                continue
            }
            kept.append(match)
        }
        return kept
    }

    // MARK: - Kinds, places, lists

    private static func members(of query: TargetQuery, _ elements: [ScreenElement], _ window: CGRect) -> [ScreenElement] {
        guard let family = query.family else { return [] }
        let all = elements.filter { element in
            family.contains(role: element.role) && (query.region.isEmpty || inRegion(element.frame, query.region, window))
        }
        // "The heading" means headings when there are any, not every piece of text.
        if let noun = query.noun {
            let exact = all.filter { $0.role.lowercased().contains(noun) }
            if !exact.isEmpty { return exact }
        }
        return all
    }

    /// Whether a frame's centre is in the named part of the window.
    static func inRegion(_ frame: CGRect, _ region: ScreenRegion, _ window: CGRect) -> Bool {
        guard !window.isNull, window.width > 0, window.height > 0 else { return true }
        let x = frame.midX, y = frame.midY
        if region.contains(.left), x > window.minX + window.width * 0.3 { return false }
        if region.contains(.right), x < window.minX + window.width * 0.7 { return false }
        if region.contains(.top), y > window.minY + max(90, window.height * 0.15) { return false }
        if region.contains(.bottom), y < window.maxY - max(60, window.height * 0.2) { return false }
        return true
    }

    /// Top to bottom, then left to right within a row, the way a person counts.
    public static func readingOrder(_ elements: [ScreenElement]) -> [ScreenElement] {
        let sorted = elements.sorted { a, b in
            a.frame.minY != b.frame.minY ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX
        }
        var rows: [[ScreenElement]] = []
        for element in sorted {
            // Same row when its middle is within half a height of the row's first thing.
            if let first = rows.last?.first, abs(element.frame.midY - first.frame.midY) <= max(4, min(first.frame.height, element.frame.height) / 2) {
                rows[rows.count - 1].append(element)
            } else {
                rows.append([element])
            }
        }
        return rows.flatMap { $0.sorted { $0.frame.minX < $1.frame.minX } }
    }

    /// The list a person means by "the results": the biggest run of like
    /// things, either stacked on one left edge or all of one size (a grid).
    /// Apps build lists out of rows, buttons, links or plain text, so the
    /// role cannot say which; the layout can.
    static func bestList(_ elements: [ScreenElement], _ window: CGRect) -> [ScreenElement] {
        let candidates = elements.filter { element in
            !element.canType && !(element.label.isEmpty && element.value.isEmpty) && !RoleFamily.menu.contains(role: element.role)
                && !RoleFamily.input.contains(role: element.role)
        }
        var groups: [String: [ScreenElement]] = [:]
        for element in candidates {
            let role = element.role.lowercased()
            groups["edge|\(role)|\(Int((element.frame.minX / 4).rounded()))", default: []].append(element)
            groups["size|\(role)|\(Int((element.frame.width / 6).rounded()))x\(Int((element.frame.height / 6).rounded()))", default: []].append(element)
        }
        var best: [ScreenElement] = []
        var bestValue = 0.0
        for (key, group) in groups.sorted(by: { $0.key < $1.key }) where group.count >= 2 {
            // A stacked list must really be stacked: one thing per row.
            if key.hasPrefix("edge"), Set(group.map { Int(($0.frame.minY / 4).rounded()) }).count < group.count { continue }
            let width = group.map(\.frame.width).reduce(0, +) / Double(group.count)
            // Wide things in the main part of the window are the content; a
            // long narrow sidebar is not. Things that can be pressed count for more.
            var value = Double(group.count).squareRoot() * Double(min(width, 600))
            if group.filter(\.canPress).count * 2 >= group.count { value *= 1.5 }
            if value > bestValue {
                bestValue = value
                best = group
            }
        }
        return readingOrder(best)
    }

    /// Edit distance, stopped early once it passes `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > limit { return limit + 1 }
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            var rowBest = current[0]
            for j in 1...max(b.count, 1) where !b.isEmpty {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return limit + 1 }
            previous = current
        }
        return previous[b.count]
    }
}
