// Text is not typed twice. Seen live: asked to improve a post it had drafted, the
// model typed the new post into the box that still held the old one; cleared the
// box and typed it again; and then sent the last two of those steps once more,
// which ran. The post was doubled, cleared and doubled again until the user spoke.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct NoDoubleTypingTests {
    static let old = "Announcing SuperSonic! Check it out here: https://github.com/sam/supersonic"
    static let new = "Meet SuperSonic, the voice assistant that operates your Mac for you. The repo: https://github.com/sam/supersonic"

    /// The page where a post is written, with this text in the box and the cursor in it.
    static func composing(_ text: String) -> ScreenSnapshot {
        Screens.make("Google Chrome", "com.google.Chrome", "Home / X", [
            el(1, "text area", "What's happening?", 300, 180, 560, 120, value: text, focused: true),
            el(2, "button", "Post", 780, 310, 80, 28),
        ])
    }

    /// A rig whose box answers the keyboard as a real one does: select all, then delete empties
    /// it; delete alone takes the last letter. Every action takes a quarter of a second.
    static func rig(_ text: String) -> ToolRig {
        let rig = ToolRig(composing(text))
        let selected = Box<Bool>()
        rig.mac.takes(0.25)
        rig.mac.onKey { combo, screen in
            guard let box = screen.elements.first else { return nil }
            switch combo {
            case "cmd+a":
                selected.add(true)
                return nil
            case "delete":
                let all = selected.all.last == true
                selected.add(false)
                return composing(all ? "" : String(box.value.dropLast()))
            default: return nil
            }
        }
        return rig
    }

    static func box(_ rig: ToolRig) -> String { rig.mac.screen.elements[0].value }

    static let clearAndType: [ToolCall] = [
        call("press", ["keys": "cmd+a"]), call("press", ["keys": "delete"]), call("type", ["into": "What's happening?", "text": .string(new)]),
    ]

    /// Runs a burst: calls that came together, one after the other.
    static func burst(_ calls: [ToolCall], _ number: Int, on rig: ToolRig, stale: Bool = false) async -> [JSONValue] {
        var results: [JSONValue] = []
        for (index, step) in calls.enumerated() {
            results.append(await rig.runner.run(step, CallContext(batch: number, index: index, size: calls.count, stale: stale, moreQueued: index < calls.count - 1)))
        }
        return results
    }

    // MARK: Steps that come back

    @Test func theLaterStepsOfABurstComingBackAreNotDoneAgain() async {
        let rig = Self.rig(Self.old + Self.new)
        rig.gate.userSpoke("yes, clear it")  // the yes that deleting needs
        #expect(await Self.burst(Self.clearAndType, 1, on: rig).allSatisfy(\.ok))
        #expect(Self.box(rig) == Self.new)
        let done = rig.mac.actions
        // The model answers the first of those results: "delete, type" again, a quarter of a second
        // after the last result. By then the box is right, and neither is done again.
        rig.clock.advance(by: 0.27)
        let again = await Self.burst(Array(Self.clearAndType.dropFirst()), 2, on: rig)
        #expect(again.allSatisfy { $0.text("did") == "That step was already done, so it was not done again." }, "\(again.map(\.json))")
        #expect(rig.mac.actions == done && Self.box(rig) == Self.new)
        // And once more, later: the model goes on repeating until the user speaks.
        rig.clock.advance(by: 4)
        _ = await Self.burst(Array(Self.clearAndType.dropFirst()), 3, on: rig)
        #expect(rig.mac.actions == done && Self.box(rig) == Self.new)
    }

    @Test func theSameStepsLongAfterAreANewPlan() async {
        let rig = Self.rig(Self.old + Self.new)
        rig.gate.userSpoke("yes, clear it")
        _ = await Self.burst(Self.clearAndType, 1, on: rig)
        // Well past the time the model takes to answer a result: it means it.
        rig.clock.advance(by: 3)
        let later = await rig.runner.run(call("press", ["keys": "delete"]), CallContext(batch: 2, index: 0, size: 1))
        #expect(later.text("did") == "Pressed delete." && Self.box(rig) == String(Self.new.dropLast()))
    }

    @Test func afterTheUserHasSpokenNothingIsAStepComingBack() async {
        let rig = Self.rig(Self.old + Self.new)
        rig.gate.userSpoke("yes, clear it")
        _ = await Self.burst(Self.clearAndType, 1, on: rig)
        rig.gate.userSpoke("delete the last letter")
        let wanted = await rig.runner.run(call("press", ["keys": "delete"]), CallContext(batch: 2, index: 0, size: 1))
        #expect(wanted.text("did") == "Pressed delete.")
    }

    @Test func aBurstIsOnlyTakenForItsEarlierOneComingBackWhenItCouldBe() {
        let burst: [(key: String, answeredAt: Double)] = [
            (ToolRunner.key(of: call("press", ["keys": "cmd+a"])), 10.0), (ToolRunner.key(of: call("press", ["keys": "delete"])), 10.2),
            (ToolRunner.key(of: call("type", ["text": "hello there"])), 10.5),
        ]
        func echoes(_ made: ToolCall, at now: Double, _ earlier: [(key: String, answeredAt: Double)] = burst) -> Bool {
            ToolRunner.echoes(made, of: earlier, now: now, within: 1.5)
        }
        // A later step of the burst, soon after an earlier step's result.
        #expect(echoes(call("press", ["keys": "delete"]), at: 10.8))
        #expect(echoes(call("type", ["text": "hello there", "app": "Chrome"]), at: 11.0))  // the same step, whether or not it says where
        // Too long after: the result it could be an answer to went out 1.6 s ago.
        #expect(!echoes(call("press", ["keys": "delete"]), at: 11.61))
        // The burst's first step is not one of its later steps: "select all" again is a new plan.
        #expect(!echoes(call("press", ["keys": "cmd+a"]), at: 10.6))
        // Another step altogether.
        #expect(!echoes(call("type", ["text": "something else"]), at: 10.6))
        // A burst of one has no later steps: "press down", then "press down" again, is twice.
        #expect(!echoes(call("press", ["keys": "down"]), at: 10.3, [(ToolRunner.key(of: call("press", ["keys": "down"])), 10.0)]))
        // Moving about is often meant again: "tab, down", then "down" once more.
        let moved: [(key: String, answeredAt: Double)] = [(ToolRunner.key(of: call("press", ["keys": "tab"])), 10.0), (ToolRunner.key(of: call("press", ["keys": "down"])), 10.3)]
        #expect(!echoes(call("press", ["keys": "down"]), at: 10.6, moved))
        #expect(echoes(call("press", ["keys": "return"]), at: 10.6, [(ToolRunner.key(of: call("press", ["keys": "tab"])), 10.0), (ToolRunner.key(of: call("press", ["keys": "return"])), 10.3)]))
        // Reading and scrolling again do no harm, and are often meant ("keep scrolling").
        let read: [(key: String, answeredAt: Double)] = [(ToolRunner.key(of: call("open", ["name": "x.com"])), 10.0), (ToolRunner.key(of: call("scroll", ["direction": "down"])), 10.3)]
        #expect(!echoes(call("scroll", ["direction": "down"]), at: 10.6, read))
        #expect(!echoes(call("see"), at: 10.6, [(ToolRunner.key(of: call("open", ["name": "x.com"])), 10.0), (ToolRunner.key(of: call("see")), 10.3)]))
    }

    // MARK: A draft is rewritten, not added to

    @Test func aDraftOfItsOwnIsReplacedWhenTheCallSaysRewrite() async {
        let rig = Self.rig("")
        #expect((await rig.run("type", ["into": "What's happening?", "text": .string(Self.old)])).ok)
        rig.gate.userSpoke("make it sound cooler")
        let result = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(result.text("did") == "Replaced what was there with the text into the text area <<<What's happening?>>>.")
        #expect(Self.box(rig) == Self.new)
        #expect(rig.mac.actions == ["type \(Self.old)", "key cmd+a", "type \(Self.new)"])
        // And again: what is there now is still its own.
        rig.gate.userSpoke("shorter")
        _ = await rig.run("type", ["into": "What's happening?", "text": "SuperSonic is here.", "replace": true])
        #expect(Self.box(rig) == "SuperSonic is here.")
    }

    @Test func withoutRewriteTheTextIsAddedAsBefore() async {
        let rig = Self.rig("")
        _ = await rig.run("type", ["into": "What's happening?", "text": "Announcing SuperSonic."])
        rig.gate.userSpoke("add a line")
        _ = await rig.run("type", ["into": "What's happening?", "text": " It is open source."])
        #expect(Self.box(rig) == "Announcing SuperSonic. It is open source.")
        #expect(!rig.mac.actions.contains("key cmd+a"))
        // The two together are still its own draft, and can be rewritten.
        rig.gate.userSpoke("rewrite it")
        _ = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(Self.box(rig) == Self.new)
    }

    @Test func textTheUserWroteIsNeverReplaced() async {
        // The user's own draft was in the box before SuperSonic typed anything.
        let rig = Self.rig("My own words, typed by hand.")
        let refused = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(refused == [
            "ok": false,
            "error": "the text area <<<What's happening?>>> holds text SuperSonic did not type, so it was not replaced. Ask the user before removing their text.",
        ])
        #expect(rig.mac.actions.isEmpty && Self.box(rig) == "My own words, typed by hand.")
    }

    @Test func aDraftTheUserHasAddedToIsNoLongerItsOwn() async {
        let rig = Self.rig("")
        _ = await rig.run("type", ["into": "What's happening?", "text": .string(Self.old)])
        rig.mac.screen = Self.composing(Self.old + " PS: typed by me.")
        await rig.runner.screenChanged()
        rig.gate.userSpoke("rewrite it")
        let refused = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(!refused.ok && !rig.mac.actions.contains("key cmd+a"))
        #expect(Self.box(rig) == Self.old + " PS: typed by me.")
    }

    @Test func whatItAddsToTheUsersTextDoesNotMakeTheTextItsOwn() async {
        let rig = Self.rig("My own words, typed by hand.")
        #expect((await rig.run("type", ["into": "What's happening?", "text": " And a line it added for me."])).ok)
        #expect(Self.box(rig) == "My own words, typed by hand. And a line it added for me.")
        rig.gate.userSpoke("rewrite it")
        let refused = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(!refused.ok && !rig.mac.actions.contains("key cmd+a"))
        #expect(Self.box(rig) == "My own words, typed by hand. And a line it added for me.")
    }

    @Test func ifTheCursorLandsInAnotherFieldThatFieldIsNotEmptied() async {
        // The draft's box and a document on one screen. Asked to put the cursor in the box, the
        // app puts it in the document: select-all there would take the user's document with it.
        func screen(draft: String, cursorInDocument: Bool) -> ScreenSnapshot {
            Screens.make("Notes", "com.apple.Notes", "Notes", [
                el(1, "text area", "Reply", 300, 180, 560, 120, value: draft, focused: !cursorInDocument),
                el(2, "text area", "Document", 300, 340, 560, 300, value: "Chapter one. The user's own writing.", focused: cursorInDocument),
            ])
        }
        let rig = ToolRig(screen(draft: "", cursorInDocument: false))
        _ = await rig.run("type", ["into": "Reply", "text": .string(Self.old)])
        #expect(rig.mac.screen.elements[0].value == Self.old)
        rig.mac.screen = screen(draft: Self.old, cursorInDocument: true)
        rig.mac.after("focus e1", show: screen(draft: Self.old, cursorInDocument: true))
        await rig.runner.screenChanged()
        rig.gate.userSpoke("rewrite it")
        let result = await rig.run("type", ["into": "Reply", "text": .string(Self.new), "replace": true])
        #expect(!result.ok && !rig.mac.actions.contains("key cmd+a"))
        #expect(rig.mac.screen.elements[1].value == "Chapter one. The user's own writing.")
    }

    @Test func ifTheCursorCannotBePutInTheBoxNothingIsSelectedOrTyped() async {
        // The box does not take the cursor: select-all would select whatever does have it.
        var things = Self.composing("").elements
        things[0] = el(1, "text area", "What's happening?", 300, 180, 560, 120)
        let rig = ToolRig(Screens.make("Google Chrome", "com.google.Chrome", "Home / X", things))
        _ = await rig.run("type", ["into": "What's happening?", "text": .string(Self.old)])
        let typed = rig.mac.screen
        rig.mac.screen = Screens.make("Google Chrome", "com.google.Chrome", "Home / X", typed.elements.map {
            ScreenElement(id: $0.id, role: $0.role, label: $0.label, value: $0.value, frame: $0.frame, focused: false, canPress: $0.canPress, canType: $0.canType)
        })
        rig.mac.after("focus e1", show: rig.mac.screen)  // the app says yes and leaves the cursor where it was
        await rig.runner.screenChanged()
        rig.gate.userSpoke("rewrite it")
        let result = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new), "replace": true])
        #expect(!result.ok && result.text("error").contains("so its text was not replaced"))
        #expect(!rig.mac.actions.contains("key cmd+a") && !rig.mac.actions.contains("type \(Self.new)"))
    }

    // MARK: The same text twice

    @Test func theTextJustTypedIsNotTypedAgainInTheSameRequest() async {
        let rig = Self.rig("")
        _ = await rig.run("type", ["into": "What's happening?", "text": .string(Self.new)])
        // Sent again long after, as a new plan: the box already ends with it.
        rig.clock.advance(by: 20)
        let again = await rig.runner.run(call("type", ["into": "What's happening?", "text": .string(Self.new)]), CallContext(batch: 7))
        #expect(again == ["ok": true, "did": "That text is already in the text area <<<What's happening?>>>, so it was not typed again."])
        #expect(Self.box(rig) == Self.new)
        // When the user asks for it again, it is typed again.
        rig.gate.userSpoke("type that once more")
        _ = await rig.runner.run(call("type", ["into": "What's happening?", "text": .string(Self.new)]), CallContext(batch: 8))
        #expect(Self.box(rig) == Self.new + Self.new)
    }

    @Test func aShortWordCanBeTypedTwice() async {
        let rig = Self.rig("")
        _ = await rig.runner.run(call("type", ["into": "What's happening?", "text": "ha"]), CallContext(batch: 1))
        rig.clock.advance(by: 20)
        _ = await rig.runner.run(call("type", ["into": "What's happening?", "text": "ha"]), CallContext(batch: 2))
        #expect(Self.box(rig) == "haha")
    }
}
