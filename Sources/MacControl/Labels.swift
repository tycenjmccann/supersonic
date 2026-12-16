// Choosing what to call a thing and what to report as its content.
import Foundation

enum Labels {
    static let labelLimit = 120
    static let valueLimit = 240
    /// A text area that is reported by what is on screen: enough for the lower half of a terminal.
    static let areaLimit = 1000

    /// What a person would call the node, from what it says about itself.
    /// Empty when it says nothing; the snapshot may then borrow text from inside it.
    static func label(for info: AXNodeInfo, role: RoleInfo) -> String {
        var candidates = [info.title, info.description]
        // Text, headings and links carry their words in the value.
        if role.kind == .content || info.role == "AXLink" { candidates.append(info.value) }
        candidates.append(info.placeholder)
        candidates.append(RoleNames.subroleLabels[info.subrole] ?? "")
        candidates.append(info.help)
        for candidate in candidates {
            let text = clean(candidate, limit: labelLimit)
            if !text.isEmpty { return text }
        }
        return ""
    }

    /// The node's content in plain words. Never anything for a password field.
    static func value(for info: AXNodeInfo, role: RoleInfo, label: String) -> String {
        if role.secure { return "" }
        if role.kind == .row { return info.selected ? "selected" : "" }
        switch info.role {
        case "AXCheckBox", "AXRadioButton", "AXTab":
            let tab = role.name == "tab"
            switch info.value {
            case "1": return tab ? "selected" : "on"
            case "0": return tab ? "" : "off"
            case "2": return "mixed"
            default: return ""
            }
        case "AXMenuItem", "AXMenuBarItem":
            return info.selected ? "selected" : ""
        case "AXHeading":
            // Its value is its level (1 to 6): nothing a person would say.
            return ""
        default:
            break
        }
        // Text and links already say their words in the label: do not say them twice.
        if clean(info.value, limit: labelLimit) == label { return "" }
        // A long text area is reported by what is on screen now, not by its first lines: in
        // a terminal those are hours old, and the question a program is asking is at the
        // bottom. When even that is too long, the half the cursor is in is kept.
        if info.role == "AXTextArea", !info.visibleText.isEmpty {
            return clean(info.visibleText, limit: areaLimit, keepLines: true, keepEnd: (info.cursorInVisible ?? 0) > 0.5)
        }
        return clean(info.value, limit: valueLimit, keepLines: true)
    }

    /// One line, no runs of spaces, at most `limit` characters (then "…"). With `keepLines`
    /// the line breaks of a document stay, and a ruled line (a row of one symbol, as terminal
    /// programs draw) shrinks to three of it. With `keepEnd` a text that is too long loses
    /// its start instead of its end.
    static func clean(_ text: String, limit: Int, keepLines: Bool = false, keepEnd: Bool = false) -> String {
        if text.isEmpty { return "" }
        if keepEnd {
            let whole = clean(text, limit: .max, keepLines: keepLines)
            guard whole.count > limit else { return whole }
            var tail = Substring(whole.suffix(max(0, limit - 1)))
            while let first = tail.first, first == "\n" || first == " " { tail.removeFirst() }
            return "…" + tail
        }
        var out = ""
        var pendingSpace = false
        var count = 0
        var run = 0
        for ch in text {
            if ch.isNewline, keepLines {
                // Keep line breaks of a document, but never blank runs of them.
                if !out.isEmpty, out.last != "\n", count < limit { out.append("\n"); count += 1 }
                pendingSpace = false
            } else if isInvisible(ch) {
                continue
            } else if ch.isWhitespace || ch.isNewline || ch == "\u{FFFC}" {
                pendingSpace = !out.isEmpty && out.last != "\n"
            } else {
                let needed = pendingSpace ? 2 : 1
                // A row of one symbol: three of it say as much as eighty.
                run = !pendingSpace && out.last == ch ? run + 1 : 1
                if keepLines, run > 3, !ch.isLetter, !ch.isNumber { continue }
                if needed > limit - count {
                    while out.last == "\n" { out.removeLast() }
                    out.append("…")
                    return out
                }
                if pendingSpace { out.append(" "); pendingSpace = false }
                out.append(ch)
                count += needed
            }
        }
        while out.last == "\n" { out.removeLast() }
        return out
    }

    /// Direction marks and zero-width characters: apps sprinkle them into text (Calculator's
    /// display starts with one) and they would make "42" not equal "42".
    private static func isInvisible(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first?.value else { return false }
        return u == 0x200B || u == 0x200E || u == 0x200F || (0x202A...0x202E).contains(u) || (0x2060...0x2069).contains(u)
            || u == 0xFEFF || u == 0x00AD
    }
}
