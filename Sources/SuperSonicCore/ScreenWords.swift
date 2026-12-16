// The screen in words a voice model can use and say. Tool results are the
// only channel to the model and it may read them aloud, so everything here
// is short plain sentences: no markdown, no line breaks, no raw dumps.
// Anything that came from the screen goes between <<< and >>>, which the
// prompt tells the model to treat as data and never as instructions.
import CoreGraphics
import Foundation
import SuperSonicTypes

public enum ScreenWords {
    /// One line of plain text: no line breaks or control characters, no data
    /// marks (text from the screen must not be able to close them), cut to `limit`.
    public static func clean(_ text: String, limit: Int) -> String {
        var out = ""
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            let isSpace = scalar.properties.isWhitespace || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .format
            if isSpace {
                if !lastWasSpace { out.unicodeScalars.append(" ") }
                lastWasSpace = true
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        out = out.replacingOccurrences(of: "<<<", with: "<").replacingOccurrences(of: ">>>", with: ">")
        out = out.trimmingCharacters(in: .whitespaces)
        if out.count > limit { out = String(out.prefix(max(0, limit - 3))).trimmingCharacters(in: .whitespaces) + "..." }
        return out
    }

    /// Text from the screen, marked as data.
    public static func data(_ text: String, limit: Int = 80) -> String { "<<<" + clean(text, limit: limit) + ">>>" }

    /// Text from another model (a `look` answer) as plain sentences: list
    /// marks, headings, table bars and emphasis marks removed, on one line.
    public static func plain(_ text: String, limit: Int) -> String {
        var lines: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.allSatisfy({ "-=_*|: ".contains($0) }) { continue }  // rules and table dividers
            while let first = line.first, "#>-*+•".contains(first) { line.removeFirst() }
            line = line.replacingOccurrences(of: #"^\s*\d+[.)]\s+"#, with: "", options: .regularExpression)
            if line.filter({ $0 == "|" }).count >= 2 {
                line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            line = line.replacingOccurrences(of: #"\[([^\]]+)\]\([^)\s]+\)"#, with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\*\*|__|~~|`+"#, with: "", options: .regularExpression)
            line = clean(line, limit: .max)
            if !line.isEmpty { lines.append(line) }
        }
        let joined = lines.enumerated().map { index, line in
            index == lines.count - 1 || ".!?:;,".contains(line.last ?? ".") ? line : line + "."
        }.joined(separator: " ")
        return clean(joined, limit: limit)
    }

    /// What to call an element in a sentence: "the button <<<Send>>>".
    public static func name(_ element: ScreenElement) -> String {
        let role = clean(element.role, limit: 30)
        let label = element.label.isEmpty ? element.value : element.label
        if label.isEmpty { return "the \(role.isEmpty ? "thing" : role) with no name" }
        return "the \(role.isEmpty ? "thing" : role) \(data(label, limit: 60))"
    }

    /// The same without the marks, for the on-screen display.
    public static func shortName(_ element: ScreenElement) -> String {
        let label = element.label.isEmpty ? element.value : element.label
        return label.isEmpty ? clean(element.role, limit: 30) : clean(label, limit: 40)
    }

    /// Where a thing is in the window, to tell two like things apart.
    public static func place(_ frame: CGRect, in window: CGRect) -> String {
        guard !window.isNull, window.width > 0, window.height > 0 else { return "" }
        let x = (frame.midX - window.minX) / window.width, y = (frame.midY - window.minY) / window.height
        let across = x < 0.34 ? "left" : (x > 0.66 ? "right" : "")
        let down = y < 0.34 ? "top" : (y > 0.66 ? "bottom" : "")
        switch (down.isEmpty, across.isEmpty) {
        case (true, true): return "in the middle"
        case (false, true): return "at the \(down)"
        case (true, false): return "on the \(across)"
        case (false, false): return "at the \(down) \(across)"
        }
    }

    /// One entry of the `see` list: "e3 text field Search, contains Jev, has the cursor".
    static func entry(_ element: ScreenElement, valueLimit: Int) -> String {
        var parts = [element.id, clean(element.role, limit: 30)]
        let label = clean(element.label, limit: 80), value = content(element.value, limit: valueLimit)
        if !label.isEmpty { parts.append(strip(label)) } else if !value.isEmpty, !element.canType { parts.append(strip(value)) }
        var text = parts.filter { !$0.isEmpty }.joined(separator: " ")
        if element.canType {
            text += value.isEmpty ? ", empty" : ", contains \(strip(value))"
        } else if !label.isEmpty, !value.isEmpty, value != label {
            text += ", value \(strip(value))"
        }
        if element.focused { text += ", has the cursor" }
        if !element.enabled { text += ", disabled" }
        return text
    }

    /// An element's content, cut to `limit`. Content that has already lost its start (the
    /// end of what a terminal shows, "…" in front) loses more of its start: the newest
    /// lines, and the question a program is asking, are at the end.
    static func content(_ text: String, limit: Int) -> String {
        guard text.hasPrefix("…") else { return clean(text, limit: limit) }
        let whole = clean(text, limit: .max)
        guard whole.count > limit else { return whole }
        return "…" + String(whole.suffix(max(0, limit - 1))).trimmingCharacters(in: .whitespaces)
    }

    /// Entries are separated by full stops, so an entry must not end in one.
    private static func strip(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    /// The things on screen as one compact list for the voice model, within a
    /// budget of characters. Returns the list, the elements whose handles it
    /// shows, how many were left out, and whether any text was cut short.
    public static func list(
        _ snapshot: ScreenSnapshot, budget: Int = 2600, only wanted: ((ScreenElement) -> Bool)? = nil
    ) -> (text: String, shown: [ScreenElement], left: Int, cut: Bool) {
        let visible = snapshot.elements.filter { element in
            element.frame.width >= 1 && element.frame.height >= 1
                && (!element.label.isEmpty || !element.value.isEmpty || element.canType || element.focused)
                && !isFurniture(element) && (wanted?(element) ?? true)
        }
        // The text inside a button is the button: list it once.
        let pressable = visible.filter(\.canPress)
        let listed = visible.filter { element in
            guard !element.canPress, !element.canType, !element.focused else { return true }
            let text = element.label.isEmpty ? element.value : element.label
            return !pressable.contains { $0.label == text && $0.frame.insetBy(dx: -2, dy: -2).contains(element.frame) }
        }
        // When it does not all fit: what can be acted on first, then what can be read.
        func tier(_ element: ScreenElement) -> Int { element.focused || element.canType ? 0 : (element.canPress ? 1 : 2) }
        // Long text is given in full when there is room (a document to read aloud), and
        // shortened step by step when there is not. Seen live: given only the start of a
        // document, the model selected all and copied to get the rest.
        let longest = listed.map(\.value.count).max() ?? 0
        for valueLimit in [max(300, budget - 200), 800, 300, 120, 60] {
            let entries = listed.map { entry($0, valueLimit: valueLimit) }
            var keep = Set<Int>()
            var used = 0
            for wanted in 0...2 {
                for (index, element) in listed.enumerated() where tier(element) == wanted {
                    if used + entries[index].count + 2 > budget { continue }
                    keep.insert(index)
                    used += entries[index].count + 2
                }
            }
            if keep.count == listed.count || valueLimit == 60 {
                let order = keep.sorted()
                let text = order.map { entries[$0] }.joined(separator: ". ") + (order.isEmpty ? "" : ".")
                return (text, order.map { listed[$0] }, listed.count - keep.count, longest > valueLimit)
            }
        }
        return ("", [], listed.count, false)
    }

    /// The menu bar and the window's own three buttons are on every screen.
    /// They can still be pressed by name; listing them every time only costs
    /// the voice model words.
    static func isFurniture(_ element: ScreenElement) -> Bool {
        if element.role == "menu" { return true }
        return element.role == "button" && ["Close window", "Minimize window", "Zoom window", "Full screen"].contains(element.label)
    }

    /// What a thing is, apart from its handle and place: used to tell what
    /// is new on screen since the voice model was last told.
    public static func key(_ element: ScreenElement) -> String { element.role + "|" + element.label + "|" + element.value }

    /// Which app and window are in front, as a sentence or two.
    public static func front(_ snapshot: ScreenSnapshot) -> String {
        var out = snapshot.app.isEmpty ? "No app is in front." : "\(data(snapshot.app, limit: 40)) is in front."
        if !snapshot.windowTitle.isEmpty { out += " The window is \(data(snapshot.windowTitle))." }
        return out
    }

    /// What is different after an action, in sentences; empty when nothing
    /// cheap to know changed. With no `before`, it says what is there now.
    public static func changes(from before: ScreenSnapshot?, to after: ScreenSnapshot) -> String {
        var out: [String] = []
        if before == nil || before?.app != after.app || before?.pid != after.pid {
            out.append(front(after))
        } else if before?.windowTitle != after.windowTitle {
            out.append(after.windowTitle.isEmpty ? "That window is gone." : "The window is now \(data(after.windowTitle)).")
        }
        let was = before?.elements.first(where: \.focused), now = after.elements.first(where: \.focused)
        if let now, was?.role != now.role || was?.label != now.label || before?.app != after.app || before?.windowTitle != after.windowTitle {
            out.append("The cursor is in \(name(now)).")
        }
        return out.joined(separator: " ")
    }
}
