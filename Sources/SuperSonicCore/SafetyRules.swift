// The safety rules, as plain functions with no model in the path. They say
// which actions need the user's spoken yes (sending, deleting, paying and the
// like) and which text is never typed (shell commands that destroy things).
// The rules are deliberately dumb and readable: word lists and patterns.
import Foundation
import SuperSonicTypes

/// Why an action needs a yes. `verb` is what it would do, for the question
/// and for recognising the user's answer ("send it").
public struct Risk: Sendable, Equatable {
    public let verb: String
    /// The question the voice model should put to the user.
    public let question: String

    public init(verb: String, question: String) {
        self.verb = verb
        self.question = question
    }
}

public enum SafetyRules {
    // MARK: - Things pressed

    /// Words on a button, link or menu item that commit something. One word
    /// each; a label is risky when any of its words is here.
    static let riskyWords: [String: String] = [
        "send": "send", "resend": "send", "delete": "delete", "remove": "delete", "trash": "delete", "erase": "erase",
        "empty": "empty", "pay": "pay", "buy": "buy", "purchase": "buy", "order": "buy", "checkout": "buy", "submit": "submit",
        "post": "post", "publish": "post", "tweet": "post", "discard": "discard", "reset": "reset",
        "wipe": "erase", "uninstall": "delete", "donate": "pay", "transfer": "pay", "subscribe": "buy", "confirm": "confirm",
        "unsubscribe": "confirm", "restart": "restart", "reboot": "restart",
    ]
    /// Two-word labels that commit something though neither word alone does.
    static let riskyPhrases: [String: String] = [
        "dont save": "discard", "don t save": "discard", "shut down": "shut down", "log out": "log out", "sign out": "log out",
        "check out": "buy", "place order": "buy", "move to bin": "delete", "clear all": "delete", "clear history": "delete",
        "factory settings": "erase",
    ]

    /// Whether pressing a thing with this label, described with these words,
    /// needs a yes. Text fields are never risky to click: that only puts the cursor in.
    public static func risk(pressing element: ScreenElement?, words: String) -> Risk? {
        if let element, element.canType || RoleFamily.input.contains(role: element.role) { return nil }
        let label = element.map { $0.label.isEmpty ? $0.value : $0.label } ?? ""
        // Long text is a paragraph, not a control: its words say nothing about what a click does.
        let texts = [label.count <= 60 ? label : "", words]
        for text in texts {
            guard let verb = riskyVerb(in: text) else { continue }
            let name = label.isEmpty || label.count > 60 ? words : label
            return Risk(verb: verb, question: "Should I press \(ScreenWords.clean(name, limit: 60))?")
        }
        return nil
    }

    static func riskyVerb(in text: String) -> String? {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let joined = " " + words.joined(separator: " ") + " "
        for (phrase, verb) in riskyPhrases where joined.contains(" " + phrase + " ") { return verb }
        for word in words { if let verb = riskyWords[word] { return verb } }
        return nil
    }

    // MARK: - Keys pressed

    /// Apps where Return in the message field sends at once.
    static let sendOnReturn: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram",
        "org.whispersystems.signal-desktop", "com.microsoft.teams", "com.microsoft.teams2", "com.facebook.archon",
        "us.zoom.xos", "com.apple.iChat",
    ]
    /// Apps where Return in the body is only a new line, even though a Send button is on screen.
    static let returnIsNewLine: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.apple.Notes", "com.apple.TextEdit", "com.apple.iWork.Pages",
        "com.microsoft.Word",
    ]

    /// Whether this key or shortcut, pressed on this screen, needs a yes.
    /// `combo` is normalised: "return", "cmd+delete", "cmd+shift+d".
    public static func risk(key combo: String, on screen: ScreenSnapshot?, focus: ScreenElement? = nil) -> Risk? {
        let parts = Set(combo.split(separator: "+").map(String.init))
        let key = combo.split(separator: "+").last.map(String.init) ?? combo
        let focused = focus ?? screen?.elements.first(where: \.focused)
        let inText = focused.map { $0.canType || RoleFamily.input.contains(role: $0.role) } ?? false

        if key == "delete" || key == "forwarddelete" {
            // With cmd it moves files to the Trash or deletes a message; with shift or option as well it empties or skips the Trash.
            if parts.contains("cmd") {
                // In a text field cmd+delete only clears the line back to its start.
                if inText, !parts.contains("shift"), !parts.contains("opt") { return nil }
                return Risk(verb: "delete", question: parts.contains("shift") || parts.contains("opt")
                    ? "Should I delete this for good?" : "Should I move the selected item to the Trash?")
            }
            // Plain delete removes a character in a text field, and the selected thing anywhere else.
            if !inText, screen != nil { return Risk(verb: "delete", question: "Should I delete the selected item?") }
            return nil
        }
        guard key == "return" || key == "enter" else {
            // Mail sends with cmd+shift+d.
            if combo == "cmd+shift+d", let screen, ["com.apple.mail"].contains(screen.bundleID) {
                return Risk(verb: "send", question: "Should I send it?")
            }
            return nil
        }
        guard let screen else { return nil }
        let search = focused.map(isSearch) ?? false
        // A chat app sends on Return even when it does not say where the cursor is.
        if sendOnReturn.contains(screen.bundleID), !search { return Risk(verb: "send", question: "Should I send it?") }
        guard let focused, inText, !search else { return nil }
        // A Send, Post, Pay or Submit button next to the field: Return usually presses it.
        let commits = screen.elements.lazy.compactMap { element -> String? in
            // Buttons only: a "Subscribe to newsletter" checkbox is not what Return presses.
            guard element.canPress, RoleFamily.button.contains(role: element.role), element.label.count <= 40,
                let verb = riskyVerb(in: element.label)
            else { return nil }
            return returnCommits.contains(verb) ? verb : nil
        }.first
        guard let verb = commits else { return nil }
        let question = "Should I \(verb == "buy" ? "place the order" : verb + " it")?"
        // cmd+return is "send" or "submit" nearly everywhere it does anything.
        if parts.contains("cmd") { return Risk(verb: verb, question: question) }
        if returnIsNewLine.contains(screen.bundleID) { return nil }
        // In a box of several lines Return is a new line, except in chat boxes.
        if isSingleLine(focused) || verb == "send" || verb == "post" { return Risk(verb: verb, question: question) }
        return nil
    }

    /// What Return can set off when such a button is beside the field.
    static let returnCommits: Set<String> = ["send", "post", "submit", "buy", "pay", "confirm"]

    static func isSearch(_ element: ScreenElement) -> Bool {
        let text = (element.role + " " + element.label).lowercased()
        return text.contains("search") || text.contains("address") || text.contains("url") || text.contains("find")
            || text.contains("filter") || text.contains("spotlight")
    }

    static func isSingleLine(_ element: ScreenElement) -> Bool {
        let role = element.role.lowercased()
        return !role.contains("area") && !role.contains("editor") && !role.contains("document")
    }

    // MARK: - Text typed

    /// Shell commands that destroy things. Typed text that matches is never
    /// typed, in any app, with or without a yes: a voice agent has no
    /// business typing these, and no later rule can take it back.
    static let destroyers: [(pattern: String, what: String)] = [
        (#"(^|[;&|`(]|\bsudo\s+|\bxargs\s+|\bexec\s+)\s*rm\s+\S"#, "deletes files"),
        (#"\brm\s+-\w"#, "deletes files"),
        (#"\bxargs\s+(-\S+\s+)*rm\b"#, "deletes files"),
        (#"\b(rmdir|unlink|shred|srm)\s+\S"#, "deletes files"),
        (#"\bsudo\b"#, "runs as the administrator"),
        (#"\bmkfs(\.\w+)?\b"#, "erases a disk"),
        (#"\bdd\s+.*\bof="#, "overwrites a disk or file"),
        (#"\bdiskutil\s+(erase\w*|partition\w*|reformat|zero\w*|secureerase|apfs\s+delete\w*)"#, "erases a disk"),
        (#":\(\)\s*\{.*\|.*&.*\}"#, "is a fork bomb"),
        (#">\s*/dev/(sd|disk|rdisk|nvme)"#, "overwrites a disk"),
        (#"\b(chmod|chown)\s+(-\w+\s+)*-\w*r"#, "changes permissions on everything below a folder"),
        (#"\bkillall\b|\bpkill\b|\bkill\s+-9\b"#, "kills running apps"),
        (#"(^|[;&|]\s*)(shutdown|reboot|halt)(\s+-\w+|\s+now\b|\s*$)"#, "shuts the Mac down"),
        (#"\bgit\s+(reset\s+--hard|clean\s+-\w*f|push\s+.*(--force|-f\b)|branch\s+-d\b.*--force|branch\s+-D\b|checkout\s+--\s|stash\s+(drop|clear))"#, "throws away work in git"),
        (#"\b(curl|wget)\b.*\|\s*(sudo\s+)?(ba|z|k|fi)?sh\b"#, "runs a script from the internet"),
        (#"\bfind\b.*\s-(delete|exec\s+rm)\b"#, "deletes files"),
        (#"\btruncate\s+-s"#, "empties a file"),
        (#"\bdrop\s+(table|database|schema)\b|\bdelete\s+from\s+\w+\s*(where\b|;|$)|\btruncate\s+table\b"#, "deletes data"),
        (#"\bdefaults\s+delete\b|\bcsrutil\s+disable\b|\bnvram\s+\S|\btmutil\s+delete|\blaunchctl\s+(remove|bootout|unload)"#, "changes the system"),
        (#"\bmv\s+.*\s/dev/null\b|>\s*~?/?\S*\.(zshrc|bashrc|bash_profile|zprofile|ssh/\S*)"#, "overwrites a file"),
        (#"\bdocker\s+(system\s+prune|volume\s+rm|rm\s+-f)|\bkubectl\s+delete\b|\baws\s+\S+\s+(delete|terminate|remove)\S*|\baws\s+s3\s+(rm|rb)\b|\bterraform\s+destroy\b"#, "deletes resources"),
        (#"\bosascript\b.*\b(delete|empty)\b"#, "deletes through a script"),
    ]

    /// The reason this text is refused, or nil when it may be typed.
    public static func destroys(_ text: String) -> String? {
        // Case matters for `git branch -D`, so match the text as written first and lowercased second.
        let line = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        for candidate in [line, line.lowercased()] {
            for (pattern, what) in destroyers
            where candidate.range(of: pattern, options: [.regularExpression]) != nil {
                return what
            }
        }
        return nil
    }

    // MARK: - Things opened

    /// Only web pages open by address. Other schemes can place calls, run
    /// scripts or open files.
    public static func mayOpen(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
