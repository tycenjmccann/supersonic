// Several presses in one call: click with "targets". Measured live: asked to
// work out a sum on the Calculator, the model sends one click per key in a
// burst, and while those are still being answered one by one it sends them
// again, several times over (29 to 39 calls for 6 presses, and one run in
// five ended on the wrong number). One call for the whole row has nothing
// left waiting, so there is nothing for it to send again.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension ToolRunner {
    /// The targets of a click that names several things, or nil when it names one.
    static func severalTargets(_ arguments: JSONValue) -> [String]? {
        for key in ["targets", "target"] {
            guard let list = arguments[key]?.array else { continue }
            let words = list.compactMap { item -> String? in
                switch item {
                case .string(let text): return text
                case .number(let value): return value.rounded() == value ? String(Int(value)) : String(value)
                default: return nil
                }
            }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            if !words.isEmpty { return words }
        }
        return nil
    }

    /// Press each thing in order. Stops at the first that cannot be found, is
    /// not clear, or needs the user's yes, and says how far it got.
    func clickInOrder(_ targets: [String]) async throws -> JSONValue {
        guard targets.count <= 30 else { return Reply.fail("That is too many things to press in one call. Give at most thirty.") }
        // The row is known by the things it presses, not by the words for them. Seen live: the
        // sum sent as "1, 2, plus, 3, 0, equals" with the request to open Calculator, and again as
        // "1, 2, Add, 3, 0, Equals" once the open's result had named the keys. Twelve plus thirty came to 84.
        let screenNow = await screen()
        let row = targets.map { words -> String in
            if case .one(let match) = TargetFinder.choose(words, in: screenNow, for: .press) {
                return "\(match.element.role.lowercased()) \((match.element.label.isEmpty ? words : match.element.label).lowercased())"
            }
            return words.lowercased()
        }
        if let reply = alreadyAsked("presses|" + row.joined(separator: "|")) { return reply }
        var pressed: [String] = []
        var first: ScreenSnapshot?

        /// What was pressed before a stop, added to the answer that explains the stop.
        func partly(_ reply: JSONValue) -> JSONValue {
            guard !pressed.isEmpty, case .object(var fields) = reply else { return reply }
            fields["did"] = .string("Clicked, in order: \(pressed.joined(separator: ", ")). Then it stopped: the rest were not pressed.")
            return .object(fields)
        }

        for (index, words) in targets.enumerated() {
            let name: String
            switch try await find(words, for: .press, tool: "click") {
            case .reply(let reply):
                return partly(reply)
            case .element(let element, let screen):
                first = first ?? screen
                let key = "press|\(element.role.lowercased())|\((element.label.isEmpty ? words : element.label).lowercased())"
                if let risk = SafetyRules.risk(pressing: element, words: words) {
                    switch gate.review(key, verb: risk.verb) {
                    case .go: break
                    case .refused: return partly(Reply.fail("The user said no, so it was not done."))
                    case .ask:
                        // Asking again "the same way" would press the earlier ones twice: only this one is left to do.
                        return partly(["ok": false, "confirm": .string("This needs the user's yes. Ask them: \(risk.question) "
                            + "Only after they say yes, call click with just that one target.")])
                    }
                }
                try await beforeActing()
                report("Clicking \(ScreenWords.shortName(element))", target: element.frame, acting: true)
                dropCache()
                try await mac.press(element)
                noteAsked(key)
                name = ScreenWords.data(ScreenWords.shortName(element), limit: 30)
            case .point(let point, let screen):
                first = first ?? screen
                let key = "press|picture|\(words.lowercased())"
                if let reply = needsYes(SafetyRules.risk(pressing: nil, words: words), key: key, tool: "click") { return partly(reply) }
                try await beforeActing()
                report("Clicking \(ScreenWords.clean(words, limit: 40))", target: CGRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24), acting: true)
                dropCache()
                try await mac.click(at: point, count: 1, right: false)
                noteAsked(key)
                name = ScreenWords.data(words, limit: 30)
            }
            noteActed()
            pressed.append(name)
            // A breath between presses, so the app has taken one before the next.
            if index < targets.count - 1 { await clock.sleep(options.betweenPresses) }
        }
        let after = await settle(from: first)
        return done("Clicked, in order: \(pressed.joined(separator: ", ")).", before: first, after: after)
    }
}
