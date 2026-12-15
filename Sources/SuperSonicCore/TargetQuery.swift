// Turns the words a person used for a thing on screen into what the finder
// ranks by: a handle, an ordinal, a kind of thing, a part of the window and
// the words of its name. Pure: no screen is needed to parse.
import Foundation

public struct TargetQuery: Sendable, Equatable {
    /// A handle from `see`, such as "e12". When set, nothing else matters.
    public var handle: String?
    /// "second" is 2; "last" is -1.
    public var ordinal: Int?
    /// The kind of thing the closing noun names ("button", "field", "result").
    public var family: RoleFamily?
    /// The closing noun itself, to prefer a heading over other text for "the heading".
    public var noun: String?
    /// True when the noun says nothing about the role ("result", "item"):
    /// the finder then looks for a list of like things.
    public var looseItem = false
    public var region: ScreenRegion = []
    /// The words of the thing's name, one spelling per meaning.
    public var words: [String] = []
    /// Every word said, ordinal and noun included. Some names are made of
    /// such words ("First name", "Delete Photo"): the finder tries the whole
    /// phrase as a name before it reads "first" as a count or "photo" as a kind.
    public var allWords: [String] = []
    /// The same without the closing noun ("first name field").
    public var allButNoun: [String] = []
    /// A lone noun that may be the thing's name ("message", "title").
    public var nounAsName: String?

    public init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Self.handle(in: trimmed) {
            handle = id
            return
        }
        var phrase = " " + TargetWords.tokens(trimmed).joined(separator: " ") + " "
        for (two, one) in Self.compounds { phrase = phrase.replacingOccurrences(of: two, with: one) }

        // Where it is. Corners first, so "top right" is not read as "top".
        for (pattern, region) in Self.regionPatterns {
            if let range = phrase.range(of: pattern, options: .regularExpression) {
                self.region.formUnion(region)
                phrase.replaceSubrange(range, with: " ")
            }
        }
        var tokens = phrase.split(separator: " ").map(String.init).filter { !TargetWords.empty.contains($0) }
        // "sidebar Downloads", "toolbar share button": the place without a preposition.
        if tokens.count > 1 {
            for (word, region) in [("sidebar", ScreenRegion.left), ("toolbar", ScreenRegion.top)] {
                if let at = tokens.firstIndex(of: word) {
                    self.region.formUnion(region)
                    tokens.remove(at: at)
                }
            }
        }
        allWords = TargetWords.meaningful(tokens).map(TargetWords.canonical)

        // "result number two" counts; "number seven" alone is the key 7.
        if let at = tokens.firstIndex(of: "number"), at + 1 < tokens.count {
            let rest = tokens.enumerated().filter { $0.offset != at && $0.offset != at + 1 }.map(\.element)
            if let n = Int(TargetWords.numbers[tokens[at + 1]] ?? tokens[at + 1]), n > 0, let noun = rest.last, TargetWords.nouns[noun] != nil {
                ordinal = n
                tokens = rest
            } else {
                tokens.remove(at: at)
                allWords = TargetWords.meaningful(tokens).map(TargetWords.canonical)
            }
        }
        // "top result" and "bottom result" count from the ends.
        if tokens.count >= 2, let last = tokens.last, TargetWords.nouns[last] != nil {
            if tokens[0] == "top" {
                ordinal = ordinal ?? 1
                tokens.removeFirst()
            } else if tokens[0] == "bottom" {
                ordinal = ordinal ?? -1
                tokens.removeFirst()
            }
        }
        var withOrdinal = tokens
        if ordinal == nil, tokens.count > 1, let at = tokens.firstIndex(where: { TargetWords.ordinals[$0] != nil }) {
            ordinal = TargetWords.ordinals[tokens[at]]
            tokens.remove(at: at)
        }

        // A lone noun: "the button" is a kind of thing; "message" may be a name.
        if tokens.count == 1, ordinal == nil, let family = TargetWords.nouns[tokens[0]] {
            self.family = family
            noun = tokens[0]
            looseItem = TargetWords.looseItems.contains(tokens[0])
            if family == .item || family == .text { nounAsName = TargetWords.canonical(tokens[0]) }
            allWords = []
            return
        }
        if let (family, loose) = Self.takeNoun(&tokens) {
            self.family = family
            noun = withOrdinal.last
            looseItem = loose
            _ = Self.takeNoun(&withOrdinal)
        }
        words = (tokens.isEmpty ? [] : TargetWords.meaningful(tokens)).map(TargetWords.canonical)
        allButNoun = (withOrdinal.isEmpty ? [] : TargetWords.meaningful(withOrdinal)).map(TargetWords.canonical)
    }

    /// True when there is nothing to look for.
    public var isEmpty: Bool { handle == nil && ordinal == nil && family == nil && words.isEmpty }

    /// Removes the closing noun and says what kind of thing it names, and
    /// whether that noun is loose about the role.
    private static func takeNoun(_ list: inout [String]) -> (RoleFamily, Bool)? {
        guard let last = list.last, let family = TargetWords.nouns[last] else { return nil }
        list.removeLast()
        guard let before = list.last else { return (family, TargetWords.looseItems.contains(last)) }
        // Two-word nouns: "text field", "menu item", "radio button", "list item".
        switch (before, last) {
        case ("text", _) where family == .input, ("list", "item"), ("table", "row"), ("table", "cell"):
            list.removeLast()
            return (family, false)
        case ("menu", "item"), ("menu", "option"):
            list.removeLast()
            return (.menu, false)
        case ("radio", "button"):
            list.removeLast()
            return (.checkbox, false)
        case ("menu", "button"), ("popup", "button"), ("dropdown", "button"), ("popup", "menu"), ("dropdown", "menu"):
            list.removeLast()
            return (.popup, false)
        default:
            return (family, TargetWords.looseItems.contains(last))
        }
    }

    /// "e12", "E12", "e 12", "handle e12", "element 12".
    static func handle(in text: String) -> String? {
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .\"'"))
        let pattern = #"^(?:(?:the\s+)?(?:handle|element|item)\s+)?e\s?(\d{1,4})$|^(?:the\s+)?(?:handle|element)\s+(\d{1,4})$"#
        guard lower.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let digits = lower.filter(\.isNumber)
        return digits.isEmpty ? nil : "e" + digits
    }

    /// "e4 link Jev result 2": a handle with words after it, as an entry of the `see` list reads.
    static func handleAndWords(in text: String) -> (handle: String, words: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(of: #"^[eE]\d{1,4}[ ,:.]+"#, options: .regularExpression) else { return nil }
        let rest = String(trimmed[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        let digits = trimmed[match].filter(\.isNumber)
        return rest.isEmpty ? nil : ("e" + digits, rest)
    }

    private static let compounds: [(String, String)] = [
        (" drop down ", " dropdown "), (" pop up ", " popup "), (" check box ", " checkbox "), (" tick box ", " checkbox "),
        (" side bar ", " sidebar "), (" tool bar ", " toolbar "), (" text box ", " textbox "), (" web site ", " website "),
        (" web page ", " webpage "),
    ]
    private static let lead = #" (?:in|on|at|from|of|near) (?:the |my |its )?"#
    private static let regionPatterns: [(String, ScreenRegion)] = [
        (lead + #"(?:top|upper) right(?: hand)?(?: corner)? "#, [.top, .right]),
        (lead + #"(?:top|upper) left(?: hand)?(?: corner)? "#, [.top, .left]),
        (lead + #"(?:bottom|lower) right(?: hand)?(?: corner)? "#, [.bottom, .right]),
        (lead + #"(?:bottom|lower) left(?: hand)?(?: corner)? "#, [.bottom, .left]),
        (lead + #"(?:left )?(?:sidebar|source list|left pane|left side|left hand side|left) "#, .left),
        (lead + #"(?:toolbar|top bar|title bar|header|top) "#, .top),
        (lead + #"(?:bottom bar|status bar|footer|bottom) "#, .bottom),
        (lead + #"(?:inspector|right pane|right side|right hand side|right) "#, .right),
        // Said, but it narrows nothing.
        (#" (?:in|on|from|of) (?:the |this |my )?(?:list|results|page|window|screen|app|dialog|form|webpage|site|website) "#, []),
    ]
}
