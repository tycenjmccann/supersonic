// Several presses in one click call: the row of keys of a sum, pressed in
// order, answered once.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct ClickInOrderTests {
    /// The Calculator with a number on its display.
    private func calculator(showing number: String) -> ScreenSnapshot {
        var things = Screens.calculator.elements
        things[0] = el(1, "text", "", 110, 130, 210, 50, value: number)
        return Screens.make("Calculator", "com.apple.calculator", "Calculator", things, frame: CGRect(x: 100, y: 100, width: 232, height: 380))
    }

    @Test func aRowOfKeysIsPressedInOrderInOneCallWithOneResult() async {
        let rig = ToolRig(Screens.calculator)
        rig.mac.after("press e20", show: calculator(showing: "42"))
        let result = await rig.run("click", ["targets": ["1", "2", "plus", "3", "0", "equals"]])
        #expect(rig.mac.actions == ["press e14 1", "press e15 2", "press e17 Add", "press e16 3", "press e18 0", "press e20 Equals"])
        #expect(result.text("did") == "Clicked, in order: <<<1>>>, <<<2>>>, <<<Add>>>, <<<3>>>, <<<0>>>, <<<Equals>>>.")
        // What the row of presses changed comes with the one result.
        #expect(result.text("new") == "<<<e1 text 42.>>>")
        // The display is told of each press as it happens, with where it is.
        #expect(rig.progress.all.map(\.doing) == ["Clicking 1", "Clicking 2", "Clicking Add", "Clicking 3", "Clicking 0", "Clicking Equals"])
        #expect(rig.progress.all.allSatisfy { $0.acting && $0.target != nil })
    }

    @Test func handlesAndWordsMixAndAListOfOneIsAnOrdinaryClick() async {
        let rig = ToolRig(Screens.calculator)
        _ = await rig.run("see")
        let mixed = await rig.run("click", ["targets": ["e6", "times", "e7"]])
        #expect(mixed.ok)
        #expect(rig.mac.actions == ["press e6 7", "press e9 Multiply", "press e7 8"])
        let one = await rig.run("click", ["targets": ["equals"]])
        #expect(one.text("did") == "Clicked the button <<<Equals>>>.")
        // Numbers written as numbers are keys too.
        _ = await rig.run("click", ["targets": [4, 5]])
        #expect(rig.mac.actions.suffix(2) == ["press e10 4", "press e11 5"])
    }

    @Test func itStopsAtAThingThatIsNotThereAndSaysHowFarItGot() async {
        let rig = ToolRig(Screens.calculator)
        let result = await rig.run("click", ["targets": ["1", "the purple star", "2"]])
        #expect(!result.ok)
        #expect(result.text("did") == "Clicked, in order: <<<1>>>. Then it stopped: the rest were not pressed.")
        #expect(result.text("error") == "Nothing on screen matches that. Call see to check what is there.")
        #expect(rig.mac.actions == ["press e14 1"])
    }

    @Test func aRiskyThingInTheRowIsNotPressedWithoutAYes() async {
        let rig = ToolRig(Screens.mail)
        let result = await rig.run("click", ["targets": ["attach", "send"]])
        #expect(rig.mac.actions == ["press e3 Attach"])
        #expect(result.text("did") == "Clicked, in order: <<<Attach>>>. Then it stopped: the rest were not pressed.")
        // Asking "the same way" again would press Attach twice: only Send is left.
        #expect(result.text("confirm") == "This needs the user's yes. Ask them: Should I press Send? Only after they say yes, call click with just that one target.")
        // Sent again without the user's yes, the row gets no further than before.
        _ = await rig.run("click", ["targets": ["send"]])
        #expect(rig.mac.actions == ["press e3 Attach"])
        rig.gate.userSpoke("yes")
        #expect((await rig.run("click", ["target": "send"])).ok)
        #expect(rig.mac.actions == ["press e3 Attach", "press e1 Send"])
    }

    @Test func stopInTheMiddleOfARowLeavesTheRestUnpressed() async {
        let rig = ToolRig(Screens.calculator)
        let gate = rig.gate
        rig.mac.onStart { step in if step.hasPrefix("press e15") { gate.halt() } }
        let result = await rig.run("click", ["targets": ["1", "2", "plus", "3", "0", "equals"]])
        #expect(result.text("stopped") != "")
        #expect(rig.mac.actions == ["press e14 1", "press e15 2"])
    }

    @Test func thereIsABreathBetweenPressesAndNoneAfterTheLast() async {
        let rig = ToolRig(Screens.calculator, options: ToolRunnerOptions())
        rig.mac.after("press e20", show: calculator(showing: "12"))
        let began = rig.clock.now
        _ = await rig.run("click", ["targets": ["7", "plus", "5", "equals"]])
        // Three pauses of 0.05 s between four presses, then the one settling pause.
        #expect(abs(rig.clock.now - began - (3 * 0.05 + 0.12)) < 1e-6)
    }

    @Test func aStepOfTheRowSentAgainAloneBeforeItsResultWasSeenIsNotPressedAgain() async {
        let rig = ToolRig(Screens.calculator)
        _ = await rig.runner.run(call("click", ["targets": ["7", "plus", "5", "equals"]]), CallContext(batch: 1))
        let again = await rig.runner.run(call("click", ["target": "equals"]), CallContext(batch: 2, stale: true))
        #expect(again.text("did") == "That step was already done, so it was not done again.")
        let whole = await rig.runner.run(call("click", ["targets": ["7", "plus", "5", "equals"]]), CallContext(batch: 3, stale: true))
        #expect(whole.text("did") == "That step was already done, so it was not done again.")
        #expect(rig.mac.actions.count == 4)
    }

    @Test func theSameRowSentAgainInOtherWordsIsNotPressedTwice() async {
        // Seen live: twelve plus thirty came to 84. The sum went out with the request to open
        // Calculator, in the model's own words for the keys; the open's result named the keys,
        // and the sum came again in those names before the first one's result was seen.
        let rig = ToolRig(Screens.calculator)
        rig.mac.after("press e20", show: calculator(showing: "42"))
        let first = await rig.runner.run(call("click", ["targets": ["1", "2", "plus", "3", "0", "equals"]]), CallContext(batch: 1, index: 0, size: 1))
        #expect(first.ok)
        let pressed = rig.mac.actions
        #expect(pressed.count == 6)
        let again = await rig.runner.run(call("click", ["targets": ["1", "2", "Add", "3", "0", "Equals"]]), CallContext(batch: 2, index: 0, size: 1, stale: true))
        #expect(again.text("did") == "That step was already done, so it was not done again.")
        #expect(rig.mac.actions == pressed)
        // Another sum is another row, also when it comes before the result was seen.
        let other = await rig.runner.run(call("click", ["targets": ["1", "2", "Add", "3", "1", "Equals"]]), CallContext(batch: 3, index: 0, size: 1, stale: true))
        #expect(other.text("did").hasPrefix("Clicked, in order:") && rig.mac.actions.count == 12)
    }

    @Test func aRowTooLongToBeMeantIsRefused() async {
        let rig = ToolRig(Screens.calculator)
        let result = await rig.run("click", ["targets": .array(Array(repeating: "7", count: 31))])
        #expect(!result.ok)
        #expect(rig.mac.actions.isEmpty)
    }
}
