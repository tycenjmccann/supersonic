// Which video a spoken name means when no file is called exactly that.
//
// A name reaches the tools by ear. Seen live: the user asked for a video by
// its name, the voice model heard and passed on two of its three words
// spelled another way and one run together (as "nick roman seawalk" would be
// for nick_robin_c_walks.mp4). Looked up word for word, nothing matched,
// three times running. So when no name holds all the words,
// the names that are near are scored here, and one that is clearly the
// nearest is taken. Pure: no files are read.
import Foundation

enum VideoNames {
    /// A name this near to the words is the video meant.
    static let near = 0.55
    /// Each word heard must be at least this much like some part of the name: one word
    /// that fits nothing ("team meeting" for Team offsite) means another video.
    static let eachWord = 0.4
    /// Names scoring within this of the best are too close to call: the user is asked.
    static let tie = 0.12

    /// The videos the words most likely mean, best first: one when it is clearly the
    /// nearest, a few when several are about as near, none when nothing is near.
    static func closest(to said: String, among files: [URL], atMost most: Int = 4) -> [URL] {
        let words = Self.words(in: said)
        guard !words.isEmpty else { return [] }
        var seen = Set<String>()
        let scored = files.filter { seen.insert($0.standardizedFileURL.path).inserted }
            .map { (url: $0, score: closeness(of: $0.deletingPathExtension().lastPathComponent, to: words)) }
            .filter { $0.score >= near }
            .sorted { $0.score > $1.score }
        guard let best = scored.first else { return [] }
        return scored.prefix { best.score - $0.score <= tie }.prefix(most).map(\.url)
    }

    /// How near a file's name is to the words heard, from 0 to 1.
    static func closeness(of name: String, to words: [String]) -> Double {
        let parts = Self.words(in: name)
        guard !parts.isEmpty, !words.isEmpty else { return 0 }
        let each = words.map { word in parts.map { alike(word, $0) }.max() ?? 0 }
        let byWord = (each.min() ?? 0) >= eachWord ? each.reduce(0, +) / Double(each.count) : 0
        // The words run together differently ("sea walk", "seawalk"): the whole name against the whole.
        let whole = alike(words.joined(), parts.joined())
        return max(byWord, whole >= 0.75 ? whole : 0)
    }

    /// How alike two words are, from 0 to 1: by the letters to change to turn one into the
    /// other, or by the longest run of letters they share, whichever says more.
    static func alike(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        let longer = Double(max(x.count, y.count))
        guard longer > 0 else { return 0 }
        return max(1 - Double(edits(x, y)) / longer, Double(shared(x, y)) / longer)
    }

    /// A name's runs of letters and digits, in lower case.
    static func words(in text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Letters to add, drop or change to turn one word into the other.
    private static func edits(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var corner = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = min(above + 1, row[j - 1] + 1, corner + (a[i - 1] == b[j - 1] ? 0 : 1))
                corner = above
            }
        }
        return row[b.count]
    }

    /// The length of the longest run of letters both words have.
    private static func shared(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var best = 0
        var row = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            var corner = 0
            for j in 1...b.count {
                let above = row[j]
                row[j] = a[i - 1] == b[j - 1] ? corner + 1 : 0
                best = max(best, row[j])
                corner = above
            }
        }
        return best
    }
}
