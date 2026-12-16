// The tools that find a thing and act on it: see, click and type. Each returns
// a short result in plain sentences; anything read from the screen is inside
// <<< >>>.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension ToolRunner {
    // MARK: - see

    func see() async throws -> JSONValue {
        guard mac.permissions.accessibility else {
            return Reply.fail("SuperSonic cannot read the screen yet. The user must allow it in System Settings, under Privacy and Security, Accessibility.")
        }
        report("Reading the screen")
        let snapshot = await screen()
        tellAll(snapshot)
        let (text, _, left, cut) = ScreenWords.list(snapshot, budget: options.seeBudget)
        var fields: [String: JSONValue] = ["ok": true, "front": .string(ScreenWords.front(snapshot))]
        if text.isEmpty {
            fields["things"] = "Nothing in this window can be read as text. Use look for a picture of it."
        } else {
            fields["things"] = .string("<<<" + text + ">>>")
            var more: [String] = []
            if left > 0 { more.append("\(left) more things are not listed. Name one to act on it.") }
            // Say so, or the model goes looking for the rest by other means.
            if cut { more.append("Long text is shown from its start only; that is all that can be read here.") }
            if !more.isEmpty { fields["more"] = .string(more.joined(separator: " ")) }
        }
        return withQuestion(.object(fields), on: snapshot)
    }

    // MARK: - click

    func click(_ arguments: JSONValue) async throws -> JSONValue {
        if let targets = Self.severalTargets(arguments), targets.count > 1 || arguments["target"]?.string == nil {
            if targets.count > 1 { return try await clickInOrder(targets) }
            return try await click(["target": .string(targets[0]), "double": arguments["double"] ?? false])
        }
        guard let words = Self.text(arguments, "target", "element", "name", "handle"), !words.isEmpty else {
            return Reply.fail("click needs a target: a few words for the thing, or a handle from see.")
        }
        let double = Self.flag(arguments, "double")
        if let reply = try await chooseInTerminal(words) { return reply }
        switch try await find(words, for: .press, tool: "click") {
        case .reply(let reply):
            return reply
        case .element(let element, let before):
            let key = "press|\(element.role.lowercased())|\((element.label.isEmpty ? words : element.label).lowercased())"
            if let reply = needsYes(SafetyRules.risk(pressing: element, words: words), key: key, tool: "click") { return reply }
            if let reply = alreadyAsked(key + (element.label.isEmpty ? "|\(Int(element.frame.midX)),\(Int(element.frame.midY))" : "") + (double ? "|x2" : "")) { return reply }
            try await beforeActing()
            report("Clicking \(ScreenWords.shortName(element))", target: element.frame, acting: true)
            dropCache()
            if double {
                try await mac.click(at: CGPoint(x: element.frame.midX, y: element.frame.midY), count: 2, right: false)
            } else {
                try await mac.press(element)
            }
            noteActed()
            let after = await settle(from: before)
            return done("\(double ? "Double-clicked" : "Clicked") \(ScreenWords.name(element)).", before: before, after: after)
        case .point(let point, let before):
            let key = "press|picture|\(words.lowercased())"
            if let reply = needsYes(SafetyRules.risk(pressing: nil, words: words), key: key, tool: "click") { return reply }
            if let reply = alreadyAsked(key) { return reply }
            try await beforeActing()
            report("Clicking \(ScreenWords.clean(words, limit: 40))", target: CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24), acting: true)
            dropCache()
            try await mac.click(at: point, count: double ? 2 : 1, right: false)
            noteActed()
            let after = await settle(from: before)
            return done("Clicked where a picture of the screen shows it. It has no name the Mac can read, so check it worked.",
                        before: before, after: after)
        }
    }

    // MARK: - type

    func type(_ arguments: JSONValue) async throws -> JSONValue {
        guard let text = Self.text(arguments, "text", "value"), !text.isEmpty else {
            return Reply.fail("type needs the text to type.")
        }
        // The deny list: no yes can unlock it.
        if let what = SafetyRules.destroys(text) ?? SafetyRules.destroys(typedTail + text) {
            return Reply.fail("That text is a command that \(what). SuperSonic never types such commands. Tell the user.")
        }
        let submit = Self.flag(arguments, "submit")
        let rewrite = Self.flag(arguments, "replace")
        let into = Self.text(arguments, "into", "field", "target") ?? ""
        var before = await screen()
        var field: ScreenElement?
        var replace = false
        // Typing where the cursor is, with a terminal's question showing: the answer is the user's.
        if into.isEmpty, let reply = questionBlocks(before, typing: true) { return reply }

        if !into.isEmpty {
            switch try await find(into, for: .type, tool: "type") {
            case .reply(let reply):
                return reply
            case .element(let element, let snapshot):
                before = snapshot
                field = element
                // "Type X into the search field" means the field should read X.
                // Only ever for a short one-line field: never clear a document.
                replace = !element.value.isEmpty && element.value.count <= 200 && !element.value.contains("\n")
                    && SafetyRules.isSingleLine(element)
            case .point(let point, let snapshot):
                before = snapshot
                try await beforeActing()
                report("Clicking \(ScreenWords.clean(into, limit: 40))", target: CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24), acting: true)
                dropCache()
                try await mac.click(at: point, count: 1, right: false)
                await clock.sleep(for: options.settle)
            }
        } else if let focused = before.elements.first(where: \.focused), focused.canType {
            field = focused
        } else {
            // No cursor that the Mac reports. One field: use it. Several: ask which.
            let fields = before.elements.filter { $0.canType && $0.enabled && $0.frame.width >= 1 }
            if fields.count == 1 {
                field = fields[0]
            } else if fields.count > 1 {
                show(before)
                let list = fields.prefix(4).map { "\($0.id) is \(ScreenWords.name($0))." }.joined(separator: " ")
                return Reply.ask("No field has the cursor. \(list) Call type again with into set to the one that is meant; ask the user if it is not clear.")
            }
        }

        // A longer field (a post, a message, a note): the text is added, unless the call says to
        // rewrite. Then what is there is replaced, but only when SuperSonic typed all of it.
        // Seen live: asked to improve a post it had drafted, the model typed the new post into
        // the box that still held the old one.
        var draft: String?
        if let field, !field.value.isEmpty, !replace {
            let key = Self.fieldKey(field, before)
            // The very text it typed here last, in this same request, is already there: not twice.
            if let last = lastTyped, last.field == key, last.text == text, last.request == gate.utteranceCount, text.count >= 12, field.value.hasSuffix(text) {
                return Reply.ok("That text is already in \(ScreenWords.name(field)), so it was not typed again.")
            }
            if rewrite {
                guard drafts[key] == field.value else {
                    return Reply.fail("\(ScreenWords.name(field)) holds text SuperSonic did not type, so it was not replaced. Ask the user before removing their text.")
                }
                draft = field.value
            }
        }
        if let reply = alreadyAsked("type|\(text)|\(field?.label ?? "")|\(submit)") { return reply }
        // Return is the risky half: in a message box it sends.
        let risk = submit ? SafetyRules.risk(key: "return", on: before, focus: field) : nil
        let riskKey = "key|return|\(before.bundleID)"
        var alreadyTyped = false
        if let risk {
            switch gate.review(riskKey, verb: risk.verb) {
            case .go:
                // The text went in when the question was asked: only Return is left.
                alreadyTyped = heldText == text
                heldText = nil
            case .refused:
                heldText = nil
                return Reply.fail("The user said no, so Return was not pressed. The text is still in the field.")
            case .ask:
                if heldText != text {
                    try await enter(text, into: field, replace: replace, draft: draft)
                    heldText = text
                }
                return Reply.confirm(risk.question, tool: "type", did: "Typed the text\(Self.place(field)). Return was not pressed.")
            }
        }
        if !alreadyTyped { try await enter(text, into: field, replace: replace, draft: draft) }
        if submit {
            try await beforeActing()
            report("Pressing return", target: field?.frame, acting: true)
            try await mac.key("return")
            typedTail = ""
        }
        if into.isEmpty { questionAnswered() }
        let after = submit && Self.inTextArea(field, before) ? await settleUntilStill(from: before) : await settle(from: before)
        if let field {
            // What the field holds now is SuperSonic's own when it was empty, or its own, before.
            let key = Self.fieldKey(field, before)
            let own = field.value.isEmpty || drafts[key] == field.value || replace
            let now = after.elements.first(where: { $0.role == field.role && $0.label == field.label && $0.canType })?.value
            drafts[key] = own && !submit ? now : nil
            lastTyped = (key, text, gate.utteranceCount)
        }
        var did = alreadyTyped ? "Pressed Return. The text was already in the field."
            : "\(draft == nil ? "Typed the text" : "Replaced what was there with the text")\(Self.place(field))\(submit ? " and pressed Return" : "")."
        // Cheap to know: whether the field shows the text. Not after Return, which often clears it.
        if !submit, let field, !Self.isSecret(field),
            let same = after.elements.first(where: { $0.role == field.role && $0.label == field.label && $0.canType }) ?? after.elements.first(where: \.focused),
            same.canType, !same.value.contains(text.prefix(40))
        {
            did += " The field does not show it, so check it went in."
        }
        return withQuestion(done(did, before: before, after: after), on: after)
    }

    /// Put the cursor in the field and type. `draft`: the field's own text, typed by SuperSonic
    /// earlier, which this text takes the place of.
    private func enter(_ text: String, into field: ScreenElement?, replace: Bool, draft: String? = nil) async throws {
        try await beforeActing()
        report("Typing", target: field?.frame, acting: true)
        dropCache()
        var replace = replace || draft != nil
        if let field {
            if !field.focused {
                do { try await mac.focus(field) } catch { try await mac.press(field) }
            }
            if replace {
                // Select-all is only safe when the cursor really is in that one-line field, or in
                // the field that still holds the draft and nothing else: an app can say yes to the
                // focus and leave the cursor in a document.
                let check = await freshScreen(keep: false)
                let cursor = check.elements.first(where: \.focused)
                replace = cursor.map {
                    $0.role == field.role && $0.label == field.label && $0.canType && (draft.map { [value = $0.value] in $0 == value } ?? SafetyRules.isSingleLine($0))
                } ?? false
                if !replace, draft != nil { throw MacControlError("The cursor could not be put in \(ScreenWords.name(field)), so its text was not replaced.") }
            }
        }
        if replace { try await mac.key("cmd+a") }
        try checkStop()
        try await mac.type(text)
        typedTail = String((typedTail + text).suffix(160))
    }

    /// A field, as the same field is known again later: by its app, kind and name.
    static func fieldKey(_ field: ScreenElement, _ screen: ScreenSnapshot) -> String {
        "\(screen.bundleID)|\(field.role.lowercased())|\(field.label.lowercased())"
    }

    private static func place(_ field: ScreenElement?) -> String {
        guard let field else { return " where the cursor is" }
        return " into \(ScreenWords.name(field))"
    }

    private static func isSecret(_ field: ScreenElement) -> Bool {
        let text = (field.role + " " + field.label).lowercased()
        return text.contains("password") || text.contains("secure") || text.contains("passcode")
    }
}
