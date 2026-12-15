// A global shortcut the way a person writes it ("ctrl+opt+s") and reads it
// ("⌃⌥S"). Plain data, so parsing and the rules can be tested without
// macOS; registering one with the system happens in HotkeyCenter.
import Foundation

struct Hotkey: Equatable, Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    enum ParseError: Error, Equatable, CustomStringConvertible {
        case empty
        case noKey
        case twoKeys(String, String)
        case unknownKey(String)
        case needsControlOrCommand
        case reserved(String)

        /// Plain words, shown in Settings when a stored shortcut is not usable.
        var description: String {
            switch self {
            case .empty: return "The shortcut is empty."
            case .noKey: return "The shortcut needs a key as well as Control, Option, Shift or Command."
            case let .twoKeys(first, second): return "The shortcut has two keys (\(first) and \(second)). Use one."
            case let .unknownKey(key): return "SuperSonic does not know the key \"\(key)\"."
            case .needsControlOrCommand: return "The shortcut must include Control or Command, or it would fire while you type."
            case let .reserved(shown): return "\(shown) belongs to macOS. Pick another."
            }
        }
    }

    /// Canonical lower-case key name: "s", "space", "f5", "1".
    let key: String
    let modifiers: Modifiers

    /// Starts or stops a session. S for SuperSonic.
    static let defaultToggle = Hotkey(key: "s", modifiers: [.control, .option])
    /// Mutes the microphone.
    static let defaultMute = Hotkey(key: "m", modifiers: [.control, .option])

    init(key: String, modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Reads "ctrl+opt+s", "Control + Option + S" or "⌃⌥S". Order does not matter.
    init(parsing text: String) throws {
        var spelled = text
        for (symbol, name) in [("⌃", "ctrl"), ("⌥", "opt"), ("⇧", "shift"), ("⌘", "cmd")] {
            spelled = spelled.replacingOccurrences(of: symbol, with: name + "+")
        }
        let tokens = spelled.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { throw ParseError.empty }
        var modifiers: Modifiers = []
        var key: String?
        for token in tokens {
            if let modifier = Self.modifierNames[token] {
                modifiers.insert(modifier)
            } else if let known = Self.canonicalKey(token) {
                if let key { throw ParseError.twoKeys(key, known) }
                key = known
            } else {
                throw ParseError.unknownKey(token)
            }
        }
        guard let key else { throw ParseError.noKey }
        // Option or Shift alone still types a character, and macOS 15 refuses such shortcuts.
        guard modifiers.contains(.control) || modifiers.contains(.command) else { throw ParseError.needsControlOrCommand }
        let parsed = Hotkey(key: key, modifiers: modifiers)
        guard !Self.reserved.contains(parsed) else { throw ParseError.reserved(parsed.display) }
        self = parsed
    }

    /// The form kept in UserDefaults: "ctrl+opt+s".
    var stored: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        return (parts + [key]).joined(separator: "+")
    }

    /// The form shown to the user, modifiers in the order macOS menus use: "⌃⌥S".
    var display: String {
        var shown = ""
        if modifiers.contains(.control) { shown += "⌃" }
        if modifiers.contains(.option) { shown += "⌥" }
        if modifiers.contains(.shift) { shown += "⇧" }
        if modifiers.contains(.command) { shown += "⌘" }
        return shown + (Self.keySymbols[key] ?? key.uppercased())
    }

    /// The same shortcut as separate keycaps, for Settings and onboarding.
    var keycaps: [String] {
        var caps: [String] = []
        if modifiers.contains(.control) { caps.append("⌃") }
        if modifiers.contains(.option) { caps.append("⌥") }
        if modifiers.contains(.shift) { caps.append("⇧") }
        if modifiers.contains(.command) { caps.append("⌘") }
        return caps + [Self.keySymbols[key] ?? key.uppercased()]
    }

    /// The hardware key code macOS registers shortcuts by (US layout positions).
    var keyCode: UInt32? { Self.keyCodes[key] }

    /// What an NSMenuItem needs to draw the shortcut beside its title; empty when it cannot.
    var menuKeyEquivalent: String {
        if key == "space" { return " " }
        return key.count == 1 ? key : ""
    }

    // MARK: Tables

    private static let modifierNames: [String: Modifiers] = [
        "ctrl": .control, "control": .control, "ctl": .control,
        "opt": .option, "option": .option, "alt": .option,
        "shift": .shift,
        "cmd": .command, "command": .command,
    ]

    private static func canonicalKey(_ token: String) -> String? {
        let aliases = ["esc": "escape", "enter": "return", "spacebar": "space", "backspace": "delete"]
        let name = aliases[token] ?? token
        return keyCodes[name] == nil ? nil : name
    }

    private static let keySymbols: [String: String] = [
        "space": "Space", "return": "↩", "escape": "⎋", "tab": "⇥", "delete": "⌫",
        "left": "←", "right": "→", "up": "↑", "down": "↓",
    ]

    private static let keyCodes: [String: UInt32] = {
        var codes: [String: UInt32] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
            "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
            "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36,
            "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
            "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let functionKeys: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (index, code) in functionKeys.enumerated() { codes["f\(index + 1)"] = code }
        return codes
    }()

    /// Shortcuts macOS itself answers to. A global shortcut on one of these
    /// would either never fire or take a system feature away.
    private static let reserved: Set<Hotkey> = [
        Hotkey(key: "space", modifiers: [.command]),  // Spotlight
        Hotkey(key: "space", modifiers: [.command, .option]),  // Finder search
        Hotkey(key: "space", modifiers: [.control]),  // previous input source
        Hotkey(key: "space", modifiers: [.control, .option]),  // next input source
        Hotkey(key: "space", modifiers: [.control, .command]),  // emoji picker
        Hotkey(key: "tab", modifiers: [.command]),
        Hotkey(key: "tab", modifiers: [.command, .shift]),
        Hotkey(key: "`", modifiers: [.command]),
        Hotkey(key: "q", modifiers: [.command]),
        Hotkey(key: "q", modifiers: [.command, .control]),  // lock screen
        Hotkey(key: "w", modifiers: [.command]),
        Hotkey(key: "h", modifiers: [.command]),
        Hotkey(key: "m", modifiers: [.command]),
        Hotkey(key: "c", modifiers: [.command]),
        Hotkey(key: "v", modifiers: [.command]),
        Hotkey(key: "x", modifiers: [.command]),
        Hotkey(key: "z", modifiers: [.command]),
        Hotkey(key: "a", modifiers: [.command]),
        Hotkey(key: "s", modifiers: [.command]),
        Hotkey(key: "f", modifiers: [.command, .control]),  // full screen
        Hotkey(key: "d", modifiers: [.command, .option]),  // show or hide the Dock
        Hotkey(key: "escape", modifiers: [.command, .option]),  // Force Quit
        Hotkey(key: "3", modifiers: [.command, .shift]),
        Hotkey(key: "4", modifiers: [.command, .shift]),
        Hotkey(key: "5", modifiers: [.command, .shift]),
        Hotkey(key: "left", modifiers: [.control]),  // Spaces
        Hotkey(key: "right", modifiers: [.control]),
        Hotkey(key: "up", modifiers: [.control]),  // Mission Control
        Hotkey(key: "down", modifiers: [.control]),
    ]
}
