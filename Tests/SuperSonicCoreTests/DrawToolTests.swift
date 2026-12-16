// The draw tool: the voice model names a subject, a model decides the strokes,
// the pointer is dragged along them in the window in front.
import CoreGraphics
import Foundation
import Testing
import SuperSonicTypes
@testable import SuperSonicCore

private struct Refusal: Error, CustomStringConvertible {
    let description: String
}

private final class FakeArtist: StrokeArtist, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [(subject: String, canvas: CGRect)] = []
    private var reply: Result<[[CGPoint]], Error> = .success([[CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 300)], [CGPoint(x: 350, y: 250)]])
    private var hook: (@Sendable () -> Void)?

    var asked: [(subject: String, canvas: CGRect)] { lock.withLock { requests } }
    func gives(_ strokes: [[CGPoint]]) { lock.withLock { reply = .success(strokes) } }
    func fails(_ words: String) { lock.withLock { reply = .failure(Refusal(description: words)) } }
    func whenAsked(_ body: @escaping @Sendable () -> Void) { lock.withLock { hook = body } }

    func strokes(for subject: String, in canvas: CGRect) async throws -> [[CGPoint]] {
        let (reply, hook) = lock.withLock { () -> (Result<[[CGPoint]], Error>, (@Sendable () -> Void)?) in
            requests.append((subject, canvas))
            return (self.reply, self.hook)
        }
        hook?()
        return try reply.get()
    }
}

private final class FakeHand: MacDrawing, @unchecked Sendable {
    private let lock = NSLock()
    private var drawings: [[[CGPoint]]] = []
    let order: Box<String>
    init(order: Box<String>) { self.order = order }
    var drawn: [[[CGPoint]]] { lock.withLock { drawings } }
    func draw(_ strokes: [[CGPoint]]) async throws {
        lock.withLock { drawings.append(strokes) }
        order.add("draw")
    }
}

private struct DrawRig {
    let clock = TestClock()
    let mac: FakeMac
    let artist = FakeArtist()
    let hand: FakeHand
    let order = Box<String>()
    let gate: SafetyGate
    let runner: ToolRunner

    init(_ screen: ScreenSnapshot) {
        mac = FakeMac(screen, clock: clock)
        hand = FakeHand(order: order)
        gate = SafetyGate(clock: clock.agentClock)
        runner = ToolRunner(mac: mac, sight: FakeSight(), gate: gate, options: .instant, drawing: DrawParts(artist: artist, hand: hand))
        let order = self.order
        mac.onStart { line in if line.hasPrefix("key ") { order.add(line) } }
        gate.userSpoke("the request")
    }

    func run(_ name: String, _ arguments: JSONValue = [:]) async -> JSONValue { await runner.run(call(name, arguments)) }
}

private func board(_ title: String, _ frame: CGRect = CGRect(x: 100, y: 100, width: 1000, height: 700)) -> ScreenSnapshot {
    Screens.make("Browser", "com.example.browser", title, [el(1, "button", "Menu", 110, 110, 40, 30)], frame: frame)
}

@Suite struct DrawToolTests {
    @Test func theArtistIsAskedForTheSubjectInsideTheWindowAndTheHandDrawsItsStrokes() async {
        let rig = DrawRig(board("Sketchpad"))
        let result = await rig.run("draw", ["subject": "a cat"])
        #expect(rig.artist.asked.map(\.subject) == ["a cat"])
        #expect(rig.artist.asked.first?.canvas == CGRect(x: 300, y: 240, width: 600, height: 420))
        #expect(rig.hand.drawn == [[[CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 300)], [CGPoint(x: 350, y: 250)]]])
        #expect(result["ok"]?.bool == true && result.text("did").contains("a cat") && result.text("did").contains("2 lines"))
    }

    @Test func theCanvasStaysWellInsideTheWindow() {
        // Whiteboards keep their tools along the edges: a stroke there presses a tool instead of drawing.
        let window = CGRect(x: -1200, y: 50, width: 1400, height: 900)
        let canvas = ToolRunner.canvas(in: window)
        #expect(window.contains(canvas))
        #expect(canvas.minX - window.minX >= 0.15 * window.width && window.maxX - canvas.maxX >= 0.15 * window.width)
        #expect(canvas.minY - window.minY >= 0.15 * window.height && window.maxY - canvas.maxY >= 0.15 * window.height)
        #expect(canvas.width >= 0.5 * window.width && canvas.height >= 0.5 * window.height)
    }

    @Test func inAWhiteboardItKnowsThePenIsChosenBeforeTheFirstStroke() async {
        // Without the pen, a drag selects or moves things.
        let tldraw = DrawRig(board("tldraw"))
        _ = await tldraw.run("draw", ["subject": "a cat"])
        #expect(tldraw.order.all == ["key d", "draw"])
        let excalidraw = DrawRig(board("Excalidraw Whiteboard"))
        _ = await excalidraw.run("draw", ["subject": "a cat"])
        #expect(excalidraw.order.all == ["key p", "draw"])
        let other = DrawRig(board("Sketchpad"))
        _ = await other.run("draw", ["subject": "a cat"])
        #expect(other.order.all == ["draw"])
    }

    @Test func drawNeedsASubject() async {
        let rig = DrawRig(board("tldraw"))
        #expect((await rig.run("draw")).text("error") == "draw needs a subject: what to draw.")
        #expect(rig.artist.asked.isEmpty && rig.hand.drawn.isEmpty)
    }

    @Test func aWindowTooSmallToDrawInIsRefused() async {
        let rig = DrawRig(board("tldraw", CGRect(x: 0, y: 0, width: 250, height: 200)))
        #expect((await rig.run("draw", ["subject": "a cat"])).text("error").contains("no window in front big enough"))
        #expect(rig.artist.asked.isEmpty && rig.hand.drawn.isEmpty)
    }

    @Test func anArtistThatCannotDrawIsToldInItsOwnWordsAndNothingIsDrawn() async {
        let rig = DrawRig(board("tldraw"))
        rig.artist.fails("The drawing model is not turned on for this AWS account.")
        let result = await rig.run("draw", ["subject": "a cat"])
        #expect(result["ok"]?.bool == false && result.text("error").contains("The drawing model is not turned on for this AWS account."))
        #expect(rig.hand.drawn.isEmpty && rig.order.all.isEmpty)
    }

    @Test func noStrokesMeansNothingIsDrawn() async {
        let rig = DrawRig(board("tldraw"))
        rig.artist.gives([])
        #expect((await rig.run("draw", ["subject": "a cat"])).text("error").contains("No drawing came back"))
        #expect(rig.hand.drawn.isEmpty && rig.order.all.isEmpty)
    }

    @Test func stoppedWhileTheArtistThinksThePenNeverTouchesDown() async {
        let rig = DrawRig(board("tldraw"))
        let gate = rig.gate
        rig.artist.whenAsked { gate.halt() }
        _ = await rig.run("draw", ["subject": "a cat"])
        #expect(rig.hand.drawn.isEmpty && rig.order.all.isEmpty)
    }

    @Test func anAgentWithoutDrawingPartsHasNoDrawTool() async {
        let plain = ToolRig(board("tldraw"))
        #expect((await plain.run("draw", ["subject": "a cat"])).text("error") == "There is no tool called draw. The tools are see, click, type, press, scroll, open and look.")
        let able = DrawRig(board("tldraw"))
        #expect((await able.run("paint")).text("error") == "There is no tool called paint. The tools are see, click, type, press, scroll, open, look and draw.")
    }

    @Test func theModelIsGivenTheToolAndItsSectionOnlyWhenTheAgentCanDraw() {
        let options = AgentOptions()
        let without = options.spec(video: false)
        #expect(without.system == AgentPrompt.system && without.tools == AgentTools.all)
        let with = options.spec(video: false, drawing: true)
        #expect(with.system == AgentPrompt.system + "\n\n" + AgentPrompt.drawing && with.tools == AgentTools.all + [AgentTools.draw])
        let both = options.spec(video: true, drawing: true)
        #expect(both.tools.map(\.name) == ["see", "click", "type", "press", "scroll", "open", "look", "record", "watch", "cut", "draw"])
        #expect(both.system == AgentPrompt.system + "\n\n" + AgentPrompt.video + "\n\n" + AgentPrompt.drawing)
        #expect(AgentTools.draw.schema["required"] == ["subject"])
    }

    @Test func aSessionThatCanDrawTellsTheModelSo() async {
        let order = Box<String>()
        let rig = await SessionRig(board("tldraw"), drawing: DrawParts(artist: FakeArtist(), hand: FakeHand(order: order))).started()
        #expect(rig.voice.started?.tools.map(\.name).last == "draw")
        #expect(rig.voice.started?.system.hasSuffix(AgentPrompt.drawing) == true)
        await rig.session.stop()
    }

    @Test func aDrawingMayTakeLongerThanAnyOtherTool() async {
        // The limit races real work, so the work is held back, not timed. Drawing gets its own, longer limit.
        let order = Box<String>()
        let artist = FakeArtist()
        let rig = await SessionRig(board("tldraw"), drawing: DrawParts(artist: artist, hand: FakeHand(order: order))) {
            $0.toolLimit = 0.05
            $0.drawLimit = 30
        }.started()
        artist.whenAsked { Thread.sleep(forTimeInterval: 0.4) }
        rig.voice.emit(.toolCall(call("draw", ["subject": "a cat"], id: "cat")))
        await eventually("drawn") { rig.voice.results.count == 1 }
        #expect(rig.voice.results.first?.contains("Drew") == true && order.all.last == "draw")
        await rig.session.stop()
    }
}
