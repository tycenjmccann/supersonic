// A program in a terminal that asks the user a question. Seen live: a coding
// assistant in Terminal asked which plan to use, and the voice model pressed
// Return on the first choice by itself. The answer is the user's. So the model
// is told the question, and no key and no text goes to that terminal until the
// user has spoken again.
import Foundation
import SuperSonicTypes

enum TerminalQuestion {
    enum Kind: Equatable {
        /// A list to move through with the arrow keys and confirm with Return.
        case list
        /// A line that waits for y or n.
        case yesNo
    }

    /// The question the terminal in front is asking, or nil: read from the last lines
    /// of the text area that has the cursor.
    static func find(in screen: ScreenSnapshot) -> (kind: Kind, text: String)? {
        guard let area = screen.elements.first(where: { $0.focused && $0.role == "text area" }) else { return nil }
        let tail = String(area.value.suffix(500))
        let lower = tail.lowercased()
        if hints.contains(where: lower.contains) { return (.list, tail) }
        // A yes-or-no prompt waits at the very end of the last line. The same marks
        // higher up are a question already answered.
        if lower.range(of: #"(\(y/n\)|\[y/n\]|\(yes/no\)|\[yes/no\])\s*[:?]?\s*$"#, options: .regularExpression) != nil { return (.yesNo, tail) }
        return nil
    }

    /// The lines of the list, without their marks and numbers, and which one is marked now.
    /// Nil when no line is marked: then it is not a list this can steer.
    static func choices(in text: String) -> (lines: [String], marked: Int)? {
        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // The hint under the list ("enter to confirm") is not a choice, and nothing below it is.
        if let hint = lines.lastIndex(where: { line in hints.contains(where: line.lowercased().contains) }) { lines = Array(lines[..<hint]) }
        lines = Array(lines.suffix(12))
        guard let marked = lines.lastIndex(where: { line in marks.contains(where: line.hasPrefix) }) else { return nil }
        return (lines.map(bare), marked)
    }

    /// Which line the user's words mean: the one that holds the most of them, if one clearly does.
    static func line(for words: String, in lines: [String]) -> Int? {
        let wanted = tokens(words).subtracting(["the", "a", "an", "one", "option", "choice", "to", "with", "and", "please"])
        guard !wanted.isEmpty else { return nil }
        let scores = lines.map { line in Double(wanted.intersection(tokens(line)).count) / Double(wanted.count) }
        guard let best = scores.max(), best >= 0.6 else { return nil }
        // "Yes" is in "Yes" and in "Yes, and do not ask again": the line that says no more than that is meant.
        let tied = lines.indices.filter { scores[$0] == best }
        let length = { (index: Int) in tokens(lines[index]).count }
        guard let shortest = tied.min(by: { length($0) < length($1) }), tied.filter({ length($0) == length(shortest) }).count == 1 else { return nil }
        return shortest
    }

    static let hints = ["enter to confirm", "enter to select", "esc to cancel"]
    private static let marks = ["❯", "›", "→", "> "]

    private static func bare(_ line: String) -> String {
        var text = Substring(line)
        while let first = text.first, "❯›→> ".contains(first) { text.removeFirst() }
        if let number = text.range(of: #"^\d{1,2}[.)]\s+"#, options: .regularExpression) { text.removeSubrange(number) }
        return String(text)
    }

    private static func tokens(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    /// What the voice model is told: the question, that it is the user's, and how to give their answer.
    static func words(_ question: (kind: Kind, text: String)) -> String {
        let shown = "<<<" + ScreenWords.content("…" + question.text, limit: 400) + ">>>"
        switch question.kind {
        case .list:
            return "A program in the terminal is asking the user to choose: \(shown) Tell the user the question and the choices in a few words and wait for their answer. Press nothing before they answer. Then call click with their choice as the target, in the words the list shows; press escape cancels. Text does not answer it."
        case .yesNo:
            return "A program in the terminal is asking the user yes or no: \(shown) Tell the user the question and wait for their answer. Type and press nothing before they answer. Then type y or n with submit true."
        }
    }
}

extension ToolRunner {
    /// The result of something that read or changed a terminal: if a question is showing
    /// now, the result says so, and when the model was told is remembered.
    func withQuestion(_ result: JSONValue, on screen: ScreenSnapshot) -> JSONValue {
        guard let question = TerminalQuestion.find(in: screen) else {
            questionToldAt = nil
            return result
        }
        // Told once. Its text is not compared: seen live, a question with a countdown in it
        // ("blocks this request in 1:26") read as a new question every second, and the
        // user's yes was refused for ever.
        if questionToldAt == nil { questionToldAt = gate.utteranceCount }
        guard case .object(var fields) = result else { return result }
        fields["ask"] = .string(TerminalQuestion.words(question))
        return .object(fields)
    }

    /// Before a key or text goes to the terminal in front: nil when it may, else the
    /// answer for the voice model. It may only once the user has spoken after the model
    /// was told the question. A question the model was never told (it came up while the
    /// program worked) is told now, and nothing is sent: Return would take its first choice.
    func questionBlocks(_ screen: ScreenSnapshot, typing: Bool, keys: [String] = []) -> JSONValue? {
        guard let question = TerminalQuestion.find(in: screen) else {
            questionToldAt = nil
            return nil
        }
        if let told = questionToldAt, gate.utteranceCount > told {
            if typing, question.kind == .list {
                return Reply.fail("The terminal is showing a list of choices. Text does not answer it: call click with the user's choice as the target.")
            }
            // Seen live: told "continue with the second one", the model pressed Return, which
            // takes whichever choice is marked. In a list only escape is a key of its own.
            if question.kind == .list, keys.contains(where: { $0 != "escape" }) {
                return Reply.fail("Return takes whichever choice is marked, which may not be the user's. Call click with the user's choice as the target instead.")
            }
            return nil
        }
        questionToldAt = gate.utteranceCount
        return Reply.ask(TerminalQuestion.words(question))
    }

    /// The user's answer has just been given to the terminal. One answer for each time the
    /// user speaks: a question that shows after it (a new one, or the same one because the
    /// answer did not take) is told again and waits for the user again.
    func questionAnswered() { questionToldAt = nil }

    /// click, while the terminal in front shows a list of choices: the user's choice is
    /// found among its lines and reached with the arrow keys, looking after each press
    /// that the mark is where it should be, then confirmed with Return. Nil when there
    /// is no such list, so click goes on as usual. Seen live: left to press the arrows
    /// itself, the voice model took the wrong choice five times in six.
    func chooseInTerminal(_ words: String) async throws -> JSONValue? {
        let before = await screen()
        guard let question = TerminalQuestion.find(in: before), question.kind == .list else { return nil }
        if let reply = questionBlocks(before, typing: false) { return reply }
        func list(_ screen: ScreenSnapshot) -> (lines: [String], marked: Int)? {
            screen.elements.first(where: { $0.focused && $0.role == "text area" }).flatMap { TerminalQuestion.choices(in: $0.value) }
        }
        guard var now = list(before) else { return nil }
        guard let wanted = TerminalQuestion.line(for: words, in: now.lines) else {
            return Reply.ask("That does not name one of the choices. Ask the user which of them they want, in the words the list shows.")
        }
        let choice = now.lines[wanted]
        var screenNow = before
        for _ in 0..<12 {
            guard let at = now.lines.lastIndex(of: choice) else { break }
            if at == now.marked { break }
            try await beforeActing()
            report("Choosing \(ScreenWords.clean(choice, limit: 40))", acting: true)
            dropCache()
            try await mac.key(at > now.marked ? "down" : "up")
            await clock.sleep(for: options.settle)
            screenNow = await freshScreen(keep: false)
            guard let next = list(screenNow) else { break }
            now = next
        }
        // Return only when the mark is seen on the user's choice.
        guard let list = list(screenNow), list.lines.indices.contains(list.marked), list.lines[list.marked] == choice else {
            return withQuestion(Reply.fail("The mark could not be moved to that choice, so nothing was chosen. Tell the user."), on: screenNow)
        }
        try await beforeActing()
        report("Choosing \(ScreenWords.clean(choice, limit: 40))", acting: true)
        dropCache()
        try await mac.key("return")
        noteActed()
        questionAnswered()
        let after = await settleUntilStill(from: screenNow)
        return withQuestion(done("Chose \(ScreenWords.data(choice, limit: 80)) in the terminal.", before: before, after: after), on: after)
    }

}
