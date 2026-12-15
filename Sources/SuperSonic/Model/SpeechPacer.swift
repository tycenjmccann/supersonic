// Which words of a reply to show while it is being spoken.
//
// The agent gives the whole text of a reply almost at once, a second or
// two in, and then the voice takes ten seconds to say it. Showing the
// newest words would show the END of the answer while the voice is still
// at its beginning. So the reply is cut into pieces short enough to read
// at a glance (a sentence, or part of a long one) and each piece is shown
// when the voice is about due to reach it, at the pace the voice speaks.
//
// There are no word timings from the service, so this is an estimate. It
// errs on the side of being slightly early, never a sentence behind.
import Foundation

struct SpeechPacer: Equatable {
    /// How fast the voice gets through text. Measured on real replies: about 13 characters a second.
    static let charactersPerSecond = 13.5
    /// The longest piece shown at once: three lines of the caption sheet.
    static let longest = 110

    private struct Piece: Equatable {
        let text: String
        /// When the voice is due to start on it.
        let start: TimeInterval
    }

    private var source = ""
    private var pieces: [Piece] = []

    /// The agent's `saying`, each time it changes. A reply that grows keeps its timing; anything else starts again.
    mutating func update(saying: String, now: TimeInterval) {
        let text = Self.tidy(saying)
        guard text != source else { return }
        if !source.isEmpty, text.hasPrefix(source) {
            append(String(text.dropFirst(source.count)), now: now)
        } else {
            pieces = []
            append(text, now: now)
        }
        source = text
    }

    /// The piece being spoken at `now`.
    func caption(at now: TimeInterval) -> String {
        (pieces.last { $0.start <= now } ?? pieces.first)?.text ?? ""
    }

    /// The last piece of the reply: what stays on the display once the voice has finished.
    var ending: String { pieces.last?.text ?? "" }

    private mutating func append(_ more: String, now: TimeInterval) {
        for text in Self.pieces(of: more) {
            // A piece starts when the one before it has been said, and never before its words have arrived.
            let free = pieces.last.map { $0.start + Double($0.text.count) / Self.charactersPerSecond } ?? now
            pieces.append(Piece(text: text, start: max(now, free)))
        }
    }

    // MARK: Cutting

    static func tidy(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// Sentences, and long sentences cut again at a comma or, failing that, between words.
    static func pieces(of text: String) -> [String] {
        var found: [String] = []
        for sentence in sentences(of: tidy(text)) {
            var rest = Substring(sentence)
            while rest.count > longest {
                let window = rest.prefix(longest)
                // Prefer the last comma, semicolon or colon in reach, unless that would leave only a few words;
                // else the last space.
                let half = window.index(window.startIndex, offsetBy: longest / 2)
                let pause = window.lastIndex(where: { ",;:".contains($0) }).flatMap { $0 >= half ? window.index(after: $0) : nil }
                let cut = pause ?? window.lastIndex(of: " ") ?? window.endIndex
                let head = rest[..<cut].trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { found.append(head) }
                rest = rest[cut...].drop { $0 == " " }
            }
            let tail = rest.trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { found.append(tail) }
        }
        return found
    }

    /// Cut after a full stop, question mark or exclamation mark that is followed by a space.
    static func sentences(of text: String) -> [String] {
        var found: [String] = []
        var current = ""
        var previous: Character?
        for character in text {
            if character == " ", let previous, ".!?…".contains(previous) {
                found.append(current)
                current = ""
            } else {
                current.append(character)
            }
            previous = character
        }
        if !current.isEmpty { found.append(current) }
        return found.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
