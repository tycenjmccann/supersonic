// What the voice model was measured to do, and how the dispatcher copes: it
// does not look again by itself, it hears a request twice, and it repeats
// the tail of a plan.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

@Suite struct FreshnessAndRepeatsTests {
    @Test func afterTheModelHasReadTheScreenEachActionTellsItWhatIsNew() async {
        let rig = ToolRig(Screens.form)
        _ = await rig.run("see")
        var things = Screens.form.elements
        things.append(el(10, "text", "", 200, 440, 300, 20, value: "That email address is not valid."))
        things.append(el(11, "button", "OK", 200, 470, 60, 28))
        rig.mac.after("press e7", show: Screens.make("Safari", "com.apple.Safari", "Sign up", things))
        let result = await rig.run("click", ["target": "terms link"])
        // Only what it has not been told: the error and its button, not the whole form again.
        #expect(result.text("new") == "<<<e10 text That email address is not valid. e11 button OK.>>>")
        // And the handles in that news work at once.
        #expect((await rig.run("click", ["target": "e11"])).ok)
        #expect(rig.mac.actions.last == "press e11 OK")
    }

    @Test func beforeItHasReadTheScreenTheNewsIsWhatTheActionChanged() async {
        // A search: the results appear. The model has never read this screen, and should not
        // need a see just to learn what its own search brought up.
        let before = Screens.make("Directory", "com.example.directory", "Directory", [
            el(1, "text field", "Search", 280, 190, 520, 36), el(2, "button", "Search", 820, 190, 100, 36), el(3, "button", "Close", 900, 600, 80, 28),
        ])
        let rig = ToolRig(before)
        var after = Screens.directory.elements
        after[1] = el(2, "text field", "Search", 280, 190, 520, 36, value: "Jev", focused: true)
        rig.mac.after("key return", show: Screens.make("Directory", "com.example.directory", "Directory", after))
        let result = await rig.run("type", ["text": "Jev", "into": "search field", "submit": true])
        let news = result.text("new")
        #expect(news.contains("e4 text Results for Jev. e5 button Jev Okafor. e6 button Jev Park. e7 button Jevon Tate."))
        // What was there before is not repeated.
        #expect(!news.contains("button Close") && !news.contains("button Search"))
        // The handles in the news work at once.
        #expect((await rig.run("click", ["target": "e6"])).text("did") == "Clicked the button <<<Jev Park>>>.")
    }

    @Test func beforeItHasReadTheScreenAnActionThatChangesNothingBigSaysNothingExtra() async {
        let rig = ToolRig(Screens.directory)
        let result = await rig.run("click", ["target": "close"])
        #expect(result["new"] == nil)
    }

    @Test func nothingNewMeansNoNews() async {
        let rig = ToolRig(Screens.directory)
        _ = await rig.run("see")
        #expect((await rig.run("press", ["keys": "tab"]))["new"] == nil)
    }

    @Test func theSameCallAfterTheRequestWasHeardAgainIsNotDoneTwice() async {
        let rig = ToolRig(Screens.finder)
        rig.gate.userSpoke("open example dot com")
        #expect((await rig.run("open", ["name": "example.com"])).ok)
        // The pause in the middle ended the first utterance; now the whole request arrives.
        rig.gate.userSpoke("open example dot com and click the link")
        let again = await rig.run("open", ["name": "example.com"])
        #expect(again == ["ok": true, "did": "That was already done a moment ago, so it was not done again."])
        #expect(rig.mac.actions == ["open url https://example.com"])
    }

    @Test func aDeliberateRepeatIsDone() async {
        let rig = ToolRig(Screens.safari)
        // Twice in one turn ("press down twice").
        _ = await rig.run("press", ["keys": "down"])
        _ = await rig.run("press", ["keys": "down"])
        // And the same request said again.
        rig.gate.userSpoke("scroll down")
        _ = await rig.run("scroll", ["direction": "down"])
        rig.gate.userSpoke("scroll down")
        _ = await rig.run("scroll", ["direction": "down"])
        #expect(rig.mac.actions == ["key down", "key down", "scroll 0,14 at 550,400", "scroll 0,14 at 550,400"])
    }

    @Test func aRestatementLongAfterIsANewRequest() async {
        let rig = ToolRig(Screens.finder)
        rig.gate.userSpoke("open example dot com")
        _ = await rig.run("open", ["name": "example.com"])
        // Nine seconds on: no longer the same breath.
        rig.clock.advance(by: 9)
        rig.gate.userSpoke("open example dot com and click the link")
        _ = await rig.run("open", ["name": "example.com"])
        #expect(rig.mac.actions.count == 2)
    }
}

@Suite struct ReplayedPlanTests {
    /// The model sends a plan in one burst, then sends its tail again as each result comes back.
    private func burst(_ rig: ToolRig, batch: Int, stale: Bool, _ targets: [String]) async -> [JSONValue] {
        var results: [JSONValue] = []
        for (index, target) in targets.enumerated() {
            let context = CallContext(batch: batch, index: index, size: targets.count, stale: stale, moreQueued: index < targets.count - 1)
            results.append(await rig.runner.run(call("click", ["target": .string(target)]), context))
        }
        return results
    }

    @Test func theTailOfAPlanSentAgainBeforeItsResultsWereSeenIsNotRunAgain() async {
        let rig = ToolRig(Screens.calculator)
        _ = await rig.run("see")
        let plan = await burst(rig, batch: 1, stale: false, ["7", "+", "5", "="])
        #expect(plan.allSatisfy { $0.ok })
        #expect(rig.mac.actions == ["press e6 7", "press e17 Add", "press e11 5", "press e20 Equals"])

        // Sent while the plan was still running, by handle this time: the same last three steps.
        let again = await burst(rig, batch: 2, stale: true, ["e17", "e11", "e20"])
        #expect(again.allSatisfy { $0.text("did") == "That step was already done, so it was not done again." })
        // Once it has started repeating, a later repeat is one too, even when it arrives
        // after every result (seen live 0.15 s after the last one).
        let once = await burst(rig, batch: 3, stale: false, ["equals"])
        #expect(once.first?.text("did") == "That step was already done, so it was not done again.")
        // Seven plus five is twelve, not twenty-two.
        #expect(rig.mac.actions == ["press e6 7", "press e17 Add", "press e11 5", "press e20 Equals"])
    }

    @Test func stepsSentAgainOneByOneAreNotRunAgainEither() async {
        // Seen live: after "7, +, 5, =" in one burst, "+" came again while the plan ran,
        // then "5", then "=" after everything had been answered. Run, that made 17.
        let rig = ToolRig(Screens.calculator)
        _ = await rig.run("see")
        _ = await burst(rig, batch: 1, stale: false, ["7", "+", "5", "="])
        let plus = await burst(rig, batch: 2, stale: true, ["e17"])
        let five = await burst(rig, batch: 3, stale: true, ["e11"])
        let equals = await burst(rig, batch: 4, stale: false, ["e20"])
        for result in plus + five + equals { #expect(result.text("did") == "That step was already done, so it was not done again.") }
        #expect(rig.mac.actions == ["press e6 7", "press e17 Add", "press e11 5", "press e20 Equals"])
    }

    @Test func aNewRequestFromTheUserEndsTheRepeating() async {
        let rig = ToolRig(Screens.calculator)
        _ = await burst(rig, batch: 1, stale: false, ["7", "+", "5", "="])
        _ = await burst(rig, batch: 2, stale: true, ["5", "="])
        #expect(rig.mac.actions.count == 4)
        rig.gate.userSpoke("press equals again")
        let asked = await burst(rig, batch: 3, stale: false, ["="])
        #expect(asked.first?.text("did") == "Clicked the button <<<Equals>>>.")
        #expect(rig.mac.actions.count == 5)
    }

    @Test func theSameStepAskedForAfterTheResultsWereSeenIsANewStep() async {
        let rig = ToolRig(Screens.calculator)
        _ = await burst(rig, batch: 1, stale: false, ["7", "+", "5", "="])
        // "And equals again": sent well after the model had every result. (Sooner, it would be the
        // plan's own last step coming back: the model answers a result within about a second.)
        rig.clock.advance(by: 2)
        let more = await burst(rig, batch: 2, stale: false, ["="])
        #expect(more.first?.text("did") == "Clicked the button <<<Equals>>>.")
        #expect(rig.mac.actions.count == 5)
    }

    @Test func aBurstSentEarlyThatIsNotTheTailOfThePlanRuns() async {
        let rig = ToolRig(Screens.calculator)
        _ = await burst(rig, batch: 1, stale: false, ["7", "+"])
        // Different steps: not a repeat, whatever the timing.
        _ = await burst(rig, batch: 2, stale: true, ["5", "="])
        #expect(rig.mac.actions == ["press e6 7", "press e17 Add", "press e11 5", "press e20 Equals"])
        // And a burst that starts with a step already asked for but then goes on runs from where it is new.
        _ = await burst(rig, batch: 3, stale: true, ["5", "9", "9"])
        #expect(rig.mac.actions.suffix(3) == ["press e20 Equals", "press e8 9", "press e8 9"])
    }

    @Test func twoOfTheSameStepInOnePlanAreBothRun() async {
        let rig = ToolRig(Screens.calculator)
        _ = await burst(rig, batch: 1, stale: false, ["7", "7", "="])
        #expect(rig.mac.actions == ["press e6 7", "press e6 7", "press e20 Equals"])
    }

    @Test func theNewsComesWithTheLastStepOfAPlan() async {
        let rig = ToolRig(Screens.calculator)
        _ = await rig.run("see")
        var showing = Screens.calculator.elements
        showing[0] = el(1, "text", "", 110, 130, 210, 50, value: "12")
        rig.mac.after("press e20", show: Screens.make("Calculator", "com.apple.calculator", "Calculator", showing, frame: CGRect(x: 100, y: 100, width: 232, height: 380)))
        let results = await burst(rig, batch: 1, stale: false, ["7", "+", "5", "="])
        #expect(results.dropLast().allSatisfy { $0["new"] == nil })
        #expect(results.last?.text("new") == "<<<e1 text 12.>>>")
    }
}
