// The vocabulary the target finder understands: how people name things on
// screen when they talk ("the send button", "second result", "Downloads in
// the sidebar"). Kept apart from the ranking so the word lists are easy to grow.
import Foundation

/// Kinds of thing a person names with a noun. Accessibility roles are mapped
/// onto these loosely (by the words in the role), because apps disagree.
public enum RoleFamily: String, Sendable, CaseIterable {
    case button, input, link, checkbox, tab, menu, item, image, text, popup, slider

    /// Whether an element's role string belongs to this family.
    func contains(role: String) -> Bool {
        let role = role.lowercased()
        switch self {
        case .button: return role.contains("button") && !role.contains("radio") && !role.contains("pop")
        case .input:
            return role.contains("field") || role.contains("text area") || role.contains("combo") || role.contains("editor")
                || role.contains("text box") || role == "search"
        case .link: return role.contains("link")
        case .checkbox: return role.contains("check") || role.contains("switch") || role.contains("toggle") || role.contains("radio")
        case .tab: return role.contains("tab") && !role.contains("table")
        case .menu: return role.contains("menu")
        case .item:
            return role.contains("row") || role.contains("cell") || role.contains("item") && !role.contains("menu")
                || role.contains("file") || role.contains("folder")
        case .image: return role.contains("image") || role.contains("icon") || role.contains("picture")
        case .text: return role == "text" || role.contains("heading") || role.contains("label") || role.contains("static")
        case .popup: return role.contains("pop") || role.contains("drop") || role.contains("picker")
        case .slider: return role.contains("slider")
        }
    }
}

/// A part of the window a person points at with words.
public struct ScreenRegion: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let left = ScreenRegion(rawValue: 1)
    public static let right = ScreenRegion(rawValue: 2)
    public static let top = ScreenRegion(rawValue: 4)
    public static let bottom = ScreenRegion(rawValue: 8)
}

enum TargetWords {
    /// Words that never help find a thing: articles and pointing words.
    static let empty: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "my", "its", "it", "there", "here", "please", "called", "named",
        "labeled", "labelled", "says", "saying", "which", "where",
    ]
    /// Small words that are dropped when other words remain, and kept when
    /// they are all there is: the "To" field, the "On" switch.
    static let weak: Set<String> = ["to", "for", "with", "and", "of", "on", "in", "at", "from", "is"]

    static let ordinals: [String: Int] = [
        "first": 1, "1st": 1, "second": 2, "2nd": 2, "third": 3, "3rd": 3, "fourth": 4, "4th": 4, "fifth": 5, "5th": 5,
        "sixth": 6, "6th": 6, "seventh": 7, "7th": 7, "eighth": 8, "8th": 8, "ninth": 9, "9th": 9, "tenth": 10, "10th": 10,
        "last": -1, "final": -1,
    ]

    static let numbers: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8",
        "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
    ]

    /// Different words for the same thing, mapped to one spelling. Both what
    /// the person said and what the screen says go through this.
    static let same: [String: String] = [
        "plus": "add", "minus": "subtract", "times": "multiply", "multiplied": "multiply", "divided": "divide", "equal": "equals",
        "okay": "ok", "prefs": "preferences", "bin": "trash", "x": "close", "dismiss": "close", "previous": "back",
        "magnifier": "search", "find": "search", "preferences": "settings", "cancelled": "cancel", "sign": "log",
    ]

    /// A label that is only a symbol, as a word.
    static let symbols: [String: String] = [
        "+": "add", "-": "subtract", "−": "subtract", "–": "subtract", "×": "multiply", "*": "multiply", "÷": "divide", "/": "divide",
        "=": "equals", "%": "percent", "✕": "close", "✖": "close", "⨯": "close", "<": "back", ">": "forward", "‹": "back",
        "›": "forward", "←": "back", "→": "forward", "…": "more", "...": "more", "?": "help", ".": "point", "±": "negate",
    ]

    /// The noun at the end of a description, and the family it names.
    static let nouns: [String: RoleFamily] = [
        "button": .button, "btn": .button,
        "field": .input, "box": .input, "input": .input, "textbox": .input, "bar": .input, "area": .input, "editor": .input,
        "body": .input, "document": .input,
        "link": .link, "hyperlink": .link,
        "checkbox": .checkbox, "toggle": .checkbox, "switch": .checkbox, "tickbox": .checkbox,
        "tab": .tab,
        "menu": .menu, "option": .menu,
        "result": .item, "item": .item, "row": .item, "entry": .item, "cell": .item, "line": .item, "message": .item,
        "email": .item, "conversation": .item, "file": .item, "folder": .item, "note": .item, "song": .item, "track": .item,
        "contact": .item, "thread": .item, "suggestion": .item, "match": .item, "hit": .item, "one": .item, "thing": .item,
        "image": .image, "picture": .image, "photo": .image, "icon": .image, "thumbnail": .image,
        "text": .text, "label": .text, "heading": .text, "title": .text, "paragraph": .text,
        "dropdown": .popup, "popup": .popup, "picker": .popup, "selector": .popup,
        "slider": .slider,
    ]

    /// Item nouns that say nothing about the role: "result" is whatever the
    /// app's list is made of, so the finder looks for a list instead.
    static let looseItems: Set<String> = [
        "result", "item", "entry", "line", "message", "email", "conversation", "file", "folder", "note", "song", "track", "contact",
        "thread", "suggestion", "match", "hit", "one", "thing", "option",
    ]

    /// Nouns that end a description of an input but are also its name:
    /// "search field" is often labelled Search, "address bar" Address.
    static let keptBeforeInput: Set<String> = ["search", "address", "url", "message", "subject", "name", "email", "password"]

    /// Lowercased, accents folded, split into words. A label that is only a
    /// symbol becomes its word, so "+" and "plus" meet.
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let trimmed = folded.trimmingCharacters(in: .whitespacesAndNewlines)
        if let word = symbols[trimmed] { return [word] }
        var out: [String] = []
        var current = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else {
                if !current.isEmpty { out.append(current); current = "" }
                // An operator inside a name still counts ("7 + 5"); other marks are punctuation.
                if "+×÷=".contains(ch), let word = symbols[String(ch)] { out.append(word) }
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// One spelling per meaning: number words to digits, synonyms folded, plurals cut.
    static func canonical(_ token: String) -> String {
        if let digit = numbers[token] { return digit }
        if let other = same[token] { return other }
        return token
    }

    /// The words that matter. A name made only of small words keeps them.
    static func meaningful(_ tokens: [String]) -> [String] {
        let content = tokens.filter { !empty.contains($0) }
        let strong = content.filter { !weak.contains($0) }
        return strong.isEmpty ? (content.isEmpty ? tokens : content) : strong
    }

    /// A label as the finder compares it: the words that matter, one spelling per meaning.
    static func canonicalTokens(_ text: String) -> [String] { meaningful(tokens(text)).map(canonical) }
}
