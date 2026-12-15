// "cmd+shift+t", "Return", "ctrl-left", "page down": what the voice model
// writes for a key press, turned into modifiers plus one key.
//
// Some of the other names for keys are adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallCore/Keys.swift. See THIRD-PARTY-NOTICES.md.
import Foundation
import SuperSonicTypes

enum Modifier: String, CaseIterable, Equatable {
    case command, shift, option, control, function

    /// The bit this modifier sets on a key event (CGEventFlags).
    var flag: UInt64 {
        switch self {
        case .shift: return 0x0002_0000
        case .control: return 0x0004_0000
        case .option: return 0x0008_0000
        case .command: return 0x0010_0000
        case .function: return 0x0080_0000
        }
    }

    /// The left-hand key for it on any Mac keyboard.
    var keyCode: UInt16 {
        switch self {
        case .command: return 55
        case .shift: return 56
        case .option: return 58
        case .control: return 59
        case .function: return 63
        }
    }
}

struct KeyCombo: Equatable {
    enum Key: Equatable {
        /// A key with a fixed place on every layout: "return", "left", "f5".
        case named(String)
        /// A key found by what it types on the user's layout: "a", "7", "/".
        case character(Character)
    }

    var modifiers: [Modifier]
    var key: Key

    /// Reads a combo, or throws in plain words naming the part it does not know.
    static func parse(_ text: String) throws -> KeyCombo {
        var modifiers: [Modifier] = []
        var key: Key?
        let parts = tokens(text)
        if parts.isEmpty { throw MacControlError("No key was given") }
        for part in parts {
            if let m = modifierNames[part] {
                if !modifiers.contains(m) { modifiers.append(m) }
                continue
            }
            if key != nil { throw MacControlError("'\(text)' names more than one key") }
            if let name = keyNames[part] ?? (KeyCodes.named[part] != nil ? part : nil) {
                key = .named(name)
            } else if let ch = spokenCharacters[part] ?? (part.count == 1 ? part.first : nil) {
                key = .character(ch)
            } else {
                throw MacControlError("'\(part)' is not a key I know")
            }
        }
        guard let key else { throw MacControlError("'\(text)' has no key, only modifiers") }
        return KeyCombo(modifiers: modifiers, key: key)
    }

    /// The key events for this combo. `layout` says which key types a character on the
    /// keyboard in use (and whether it needs Shift), so "cmd+a" is right on any layout.
    func events(layout: (Character) -> KeyboardLayout.Stroke?) throws -> [InputEvent] {
        var held = modifiers
        switch key {
        case .named(let name):
            guard let code = KeyCodes.named[name] else { throw MacControlError("'\(name)' is not a key I know") }
            return InputPlans.combo(modifiers: held, keyCode: code, extraFlags: KeyCodes.extraFlags(forNamed: name))
        case .character(let ch):
            guard let stroke = layout(ch) else { throw MacControlError("There is no '\(ch)' key on this keyboard") }
            if stroke.shift, !held.contains(.shift) { held.append(.shift) }
            return InputPlans.combo(modifiers: held, keyCode: stroke.code)
        }
    }

    /// Splits on "+", and on spaces and hyphens when they separate names ("ctrl-left", "shift tab").
    static func tokens(_ text: String) -> [String] {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for (symbol, name) in [("⌘", "cmd+"), ("⌥", "option+"), ("⌃", "control+"), ("⇧", "shift+")] {
            s = s.replacingOccurrences(of: symbol, with: name)
        }
        // "cmd + a" means the same as "cmd+a".
        if s != "+" { s = s.replacingOccurrences(of: #"\s*\+\s*"#, with: "+", options: .regularExpression) }
        // Names said as two words become one before the split.
        for (spoken, name) in twoWordKeys { s = s.replacingOccurrences(of: spoken, with: name) }
        var out: [String] = []
        var current = ""
        let chars = Array(s)
        for (i, ch) in chars.enumerated() {
            let last = i == chars.count - 1
            // A separator at the very end, or right after another one, is the key itself: "cmd+-", "cmd++".
            let isSeparator = (ch == "+" || ch == "-" || ch == " ") && !current.isEmpty && !last
            if isSeparator {
                out.append(current)
                current = ""
            } else if ch == " " {
                continue
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static let twoWordKeys: [(String, String)] = [
        ("page down", "pagedown"), ("page up", "pageup"), ("page_down", "pagedown"), ("page_up", "pageup"),
        ("forward delete", "forwarddelete"), ("caps lock", "capslock"), ("space bar", "space"),
        ("left arrow", "left"), ("right arrow", "right"), ("up arrow", "up"), ("down arrow", "down"),
        ("arrow left", "left"), ("arrow right", "right"), ("arrow up", "up"), ("arrow down", "down"),
    ]

    static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "meta": .command, "super": .command, "win": .command,
        "shift": .shift,
        "option": .option, "opt": .option, "alt": .option,
        "control": .control, "ctrl": .control, "ctl": .control,
        "fn": .function, "function": .function, "globe": .function,
    ]

    /// Other things people call the named keys.
    static let keyNames: [String: String] = [
        "enter": "return", "ret": "return", "↩": "return",
        "esc": "escape",
        "backspace": "delete", "bksp": "delete", "del": "forwarddelete",
        "pgup": "pageup", "pgdn": "pagedown",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
        "leftarrow": "left", "rightarrow": "right", "uparrow": "up", "downarrow": "down",
        "←": "left", "→": "right", "↑": "up", "↓": "down",
        "spacebar": "space", "⇥": "tab", "⎋": "escape", "⌫": "delete",
    ]

    /// Keys people name instead of typing: "cmd+plus", "cmd+comma".
    static let spokenCharacters: [String: Character] = [
        "plus": "=", "minus": "-", "equal": "=", "equals": "=", "comma": ",", "period": ".", "dot": ".",
        "slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'", "backtick": "`", "grave": "`",
    ]
}
