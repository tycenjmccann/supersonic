// Keys as the voice model writes them ("Command+W", "cmd-w", "enter",
// "page down") turned into the one spelling the Mac module takes
// ("cmd+w", "return", "pagedown"). Pure.
import Foundation

public enum KeyNames {
    static let modifiers: [String: String] = [
        "cmd": "cmd", "command": "cmd", "meta": "cmd", "super": "cmd", "⌘": "cmd",
        "ctrl": "ctrl", "control": "ctrl", "⌃": "ctrl",
        "opt": "opt", "option": "opt", "alt": "opt", "⌥": "opt",
        "shift": "shift", "⇧": "shift",
        "fn": "fn", "function": "fn",
    ]
    static let order = ["cmd", "ctrl", "opt", "shift", "fn"]
    static let keys: [String: String] = [
        "return": "return", "enter": "return", "↩": "return", "esc": "escape", "escape": "escape",
        "delete": "delete", "backspace": "delete", "⌫": "delete", "del": "forwarddelete", "forwarddelete": "forwarddelete",
        "space": "space", "spacebar": "space", "tab": "tab",
        "up": "up", "down": "down", "left": "left", "right": "right", "uparrow": "up", "downarrow": "down",
        "leftarrow": "left", "rightarrow": "right", "arrowup": "up", "arrowdown": "down", "arrowleft": "left", "arrowright": "right",
        "pageup": "pageup", "pagedown": "pagedown", "pgup": "pageup", "pgdn": "pagedown", "home": "home", "end": "end",
        "plus": "+", "equals": "=", "equal": "=", "minus": "-", "hyphen": "-", "dash": "-", "comma": ",", "period": ".", "dot": ".",
        "slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'", "backtick": "`", "tilde": "`",
        "leftbracket": "[", "rightbracket": "]", "openbracket": "[", "closebracket": "]",
    ]

    /// One combination in the Mac module's spelling, or nil when it is not a key.
    public static func normalise(_ raw: String) -> String? {
        var text = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        for symbol in ["⌘", "⌃", "⌥", "⇧"] { text = text.replacingOccurrences(of: symbol, with: symbol + "+") }
        // Two-word key names said or written apart.
        for (two, one) in [("page up", "pageup"), ("page down", "pagedown"), ("forward delete", "forwarddelete"), ("up arrow", "up"),
                           ("down arrow", "down"), ("left arrow", "left"), ("right arrow", "right"), ("arrow up", "up"),
                           ("arrow down", "down"), ("arrow left", "left"), ("arrow right", "right"), ("space bar", "space"),
                           ("left bracket", "["), ("right bracket", "]"), ("open bracket", "["), ("close bracket", "]")]
        {
            text = text.replacingOccurrences(of: two, with: one)
        }
        // Parts are joined by "+", by spaces, or by "-" between words ("cmd-w").
        // A "+" or "-" with nothing before it is the key itself ("cmd++", "cmd+-").
        var parts: [String] = []
        var current = ""
        var afterPlus = false
        let characters = Array(text)
        for (index, ch) in characters.enumerated() {
            var plus = false
            switch ch {
            case " ":
                if !current.isEmpty { parts.append(current); current = "" }
                plus = afterPlus
            case "+":
                if !current.isEmpty {
                    parts.append(current)
                    current = ""
                    plus = true
                } else if parts.isEmpty || afterPlus {
                    parts.append("+")
                } else {
                    plus = true
                }
            case "-":
                let joins = !current.isEmpty && index + 1 < characters.count && (characters[index + 1].isLetter || characters[index + 1].isNumber)
                if !current.isEmpty { parts.append(current); current = "" }
                if !joins { parts.append("-") }
            default:
                current.append(ch)
            }
            afterPlus = plus
        }
        if !current.isEmpty { parts.append(current) }
        guard let last = parts.last else { return nil }

        // Everything before the last part must be a modifier; the last part is the key.
        var mods = Set<String>()
        for part in parts.dropLast() {
            guard let mod = modifiers[part] else { return nil }
            mods.insert(mod)
        }
        let key: String
        if let named = keys[last] {
            key = named
        } else if last.count == 1 || last.range(of: #"^f\d{1,2}$"#, options: .regularExpression) != nil {
            key = last
        } else {
            return nil  // a word that is not a key ("hello"), or only modifiers ("shift")
        }
        return (order.filter(mods.contains) + [key]).joined(separator: "+")
    }

    /// A request that may hold several presses in order: "cmd+a, cmd+c" or
    /// "cmd+a then cmd+c". Nil when any part is not a key.
    public static func sequence(_ raw: String) -> [String]? {
        let pieces = raw.replacingOccurrences(of: " then ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: " and then ", with: ",", options: .caseInsensitive)
            .split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init)
        var out: [String] = []
        for piece in pieces where !piece.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let combo = normalise(piece) else { return nil }
            out.append(combo)
        }
        return out.isEmpty ? nil : out
    }
}
