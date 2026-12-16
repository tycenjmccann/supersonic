// Drawing with the mouse, without a mouse: the smoothing and the plan are
// checked as numbers, and the controller is driven through a sink that only
// records. Nothing here moves the pointer.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

/// How far `point` is from the nearest place on `line`.
private func distance(from point: CGPoint, to line: [CGPoint]) -> CGFloat {
    var best = CGFloat.infinity
    for (a, b) in zip(line, line.dropFirst()) {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let size = dx * dx + dy * dy
        let share = size > 0 ? min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / size, 0), 1) : 0
        best = min(best, distance(point, CGPoint(x: a.x + dx * share, y: a.y + dy * share)))
    }
    return best
}

private func steps(_ points: [CGPoint]) -> [CGFloat] { zip(points, points.dropFirst()).map { distance($0, $1) } }

/// The turn at each inner point, in degrees.
private func turns(_ points: [CGPoint]) -> [CGFloat] {
    guard points.count > 2 else { return [] }
    return (1..<(points.count - 1)).map { index in
        let a = atan2(points[index].y - points[index - 1].y, points[index].x - points[index - 1].x)
        let b = atan2(points[index + 1].y - points[index].y, points[index + 1].x - points[index].x)
        var turn = abs(b - a) * 180 / .pi
        if turn > 180 { turn = 360 - turn }
        return turn
    }
}

@Suite struct StrokeSmoothingTests {
    /// A line that bends gently, its waypoints close together in places and far apart in others.
    static let wave = [
        CGPoint(x: 0, y: 0), CGPoint(x: 150, y: 40), CGPoint(x: 170, y: 55), CGPoint(x: 180, y: 70), CGPoint(x: 260, y: 130),
        CGPoint(x: 400, y: 120), CGPoint(x: 430, y: 100),
    ]

    @Test func theCurvePassesThroughEveryWaypoint() {
        let samples = StrokeSmoothing.samples(through: Self.wave, spacing: 3, limit: 10_000)
        #expect(samples.first == Self.wave.first && samples.last == Self.wave.last)
        for waypoint in Self.wave {
            #expect(distance(from: waypoint, to: samples) < 0.3, "misses \(waypoint)")
        }
    }

    @Test func gentleBendsAreRoundedNotKinked() {
        // The waypoints turn by up to 41 degrees at one place; the curve spreads each turn over many small steps.
        #expect((turns(Self.wave).max() ?? 0) > 40)
        let samples = StrokeSmoothing.samples(through: Self.wave, spacing: 3, limit: 10_000)
        #expect((turns(samples).max() ?? 99) < 10)
    }

    @Test func theStepsAreAllOneLength() {
        let samples = StrokeSmoothing.samples(through: Self.wave, spacing: 3, limit: 10_000)
        let all = steps(samples)
        let (shortest, longest) = (all.min() ?? 0, all.max() ?? 99)
        #expect(longest <= 3.0001 && longest > 2.9)  // the spacing asked for, a little less so the last step is whole
        #expect(shortest > longest * 0.97)
    }

    @Test func aClosedLoopCloses() {
        // Twelve points round a circle, the first given again at the end.
        let centre = CGPoint(x: 300, y: 300)
        var ring = (0..<12).map { index -> CGPoint in
            let angle = CGFloat(index) * .pi / 6
            return CGPoint(x: centre.x + 100 * cos(angle), y: centre.y + 100 * sin(angle))
        }
        ring.append(ring[0])
        let samples = StrokeSmoothing.samples(through: ring, spacing: 3, limit: 10_000)
        #expect(samples.first == ring[0] && samples.last == ring[0])
        // Round all the way, and no kink where the end meets the start.
        for point in samples { #expect(abs(distance(point, centre) - 100) < 0.5) }
        let joined = [samples[samples.count - 2], samples[0], samples[1]]
        #expect((turns(joined).first ?? 99) < 4)
    }

    @Test func twoPointsMakeAStraightLine() {
        let (from, to) = (CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 60))
        let samples = StrokeSmoothing.samples(through: [from, to], spacing: 3, limit: 10_000)
        #expect(samples.first == from && samples.last == to)
        #expect(samples.count == 39)  // 111.8 points long: 38 steps of just under 3
        for point in samples { #expect(distance(from: point, to: [from, to]) < 1e-9) }
        let all = steps(samples)
        #expect((all.max() ?? 99) - (all.min() ?? 0) < 1e-9)
    }

    @Test func theNumberOfPointsIsCapped() {
        // 10 000 points long: 3 335 steps at the spacing asked for.
        let long = [CGPoint(x: 0, y: 0), CGPoint(x: 6000, y: 0), CGPoint(x: 6000, y: 4000)]
        let samples = StrokeSmoothing.samples(through: long, spacing: 3, limit: 500)
        #expect(samples.count <= 500 && samples.count > 490)
        #expect(samples.first == long.first && samples.last == long.last && samples.contains(long[1]))
        // More corners than points allowed: still capped, still from the first point to the last.
        let zigzag = (0..<300).map { CGPoint(x: CGFloat($0) * 10, y: $0 % 2 == 0 ? 0 : 40) }
        let few = StrokeSmoothing.samples(through: zigzag, spacing: 3, limit: 100)
        #expect(few.count <= 100 && few.count > 90)
        #expect(few.first == zigzag.first && few.last == zigzag.last)
    }

    @Test func waypointsAbsurdlyFarApartAreCappedNotStoppedOn() {
        // No screen is this wide, and the controller refuses such points; the arithmetic must still not stop the app.
        let far = [CGPoint(x: 0, y: 0), CGPoint(x: 1e30, y: 0)]
        let samples = StrokeSmoothing.samples(through: far, spacing: 3, limit: 100)
        #expect(samples.count <= 100 && samples.count > 90 && samples.first == far[0] && samples.last == far[1])
        let further = [CGPoint(x: -1e308, y: 0), CGPoint(x: 1e308, y: 0), CGPoint(x: 0, y: 1e308)]
        #expect(StrokeSmoothing.samples(through: further, spacing: 3, limit: 100).count <= 100)
    }

    @Test func sharpCornersStaySharp() {
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 90, y: 0), CGPoint(x: 90, y: 90), CGPoint(x: 0, y: 90), CGPoint(x: 0, y: 0)]
        let samples = StrokeSmoothing.samples(through: square, spacing: 3, limit: 10_000)
        for corner in square { #expect(samples.contains(corner)) }
        for point in samples { #expect(distance(from: point, to: square) < 1e-9, "\(point) is off the square") }
    }

    @Test func pointsGivenTwiceOrBrokenAreLeftOut() {
        let place = CGPoint(x: 5, y: 5)
        #expect(StrokeSmoothing.samples(through: [place, place, place], spacing: 3, limit: 100) == [place])
        #expect(StrokeSmoothing.samples(through: [], spacing: 3, limit: 100).isEmpty)
        let broken = [CGPoint(x: 0, y: 0), CGPoint(x: CGFloat.nan, y: 5), CGPoint(x: 30, y: 0)]
        #expect(StrokeSmoothing.samples(through: broken, spacing: 3, limit: 100) == (0...10).map { CGPoint(x: CGFloat($0) * 3, y: 0) })
    }
}

@Suite struct DrawPlanTests {
    let a = CGPoint(x: 10, y: 10)
    let b = CGPoint(x: 13, y: 10)
    let c = CGPoint(x: 16, y: 10)

    @Test func aStrokeIsTheButtonDownADragThroughEveryPointAndTheButtonUp() {
        // The waits are part of the plan: 5 ms after each point, 40 ms between strokes.
        #expect(DrawPlan.events(for: [[a, b, c], [c, a]]) == [
            .mouseMove(a), .pause(milliseconds: 20), .mouseDown(a, .left, click: 1), .pause(milliseconds: 15),
            .mouseDrag(b, .left), .pause(milliseconds: 5), .mouseDrag(c, .left), .pause(milliseconds: 5),
            .mouseUp(c, .left, click: 1),
            .pause(milliseconds: 40),
            .mouseMove(c), .pause(milliseconds: 20), .mouseDown(c, .left, click: 1), .pause(milliseconds: 15),
            .mouseDrag(a, .left), .pause(milliseconds: 5),
            .mouseUp(a, .left, click: 1),
        ])
        #expect(DrawPlan.events(for: []).isEmpty && DrawPlan.events(for: [[]]).isEmpty)
    }

    @Test func aLongDrawingGetsLongerStepsNotMoreTime() throws {
        // Forty strokes of 3 000 points each: 40 000 steps at the usual spacing.
        let strokes = (0..<40).map { [CGPoint(x: 0, y: CGFloat($0) * 10), CGPoint(x: 3000, y: CGFloat($0) * 10)] }
        let paths = try DrawPlan.paths(for: strokes) { _ in true }
        let count = paths.reduce(0) { $0 + $1.count }
        #expect(count <= 8000 + 2 * strokes.count && count > 7000)
        for (stroke, path) in zip(strokes, paths) { #expect(path.first == stroke.first && path.last == stroke.last) }
    }

    @Test func aDrawingOfHundredsOfStrokesIsRefused() {
        let dot = [CGPoint(x: 5, y: 5), CGPoint(x: 9, y: 5)]
        #expect(throws: Never.self) { try DrawPlan.paths(for: Array(repeating: dot, count: 400)) { _ in true } }
        #expect { try DrawPlan.paths(for: Array(repeating: dot, count: 401)) { _ in true } } throws: {
            "\($0)" == "That drawing has too many strokes to draw"
        }
        let endless = [Array(repeating: dot, count: 25_001).flatMap { $0 }]
        #expect(throws: MacControlError.self) { try DrawPlan.paths(for: endless) { _ in true } }
    }
}

/// Lets a test cancel a task from inside the sink, however early the sink is reached.
private final class Canceller: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var task: Task<Void, Error>?

    func watch(_ task: Task<Void, Error>) {
        self.task = task
        ready.signal()
    }

    func cancel() {
        ready.wait()
        task?.cancel()
    }
}

@Suite struct DrawingTests {
    func controller(_ sink: RecordingSink, trusted: Bool = true) -> MacController {
        MacController(sink: sink, trusted: { trusted }, displays: { ControllerTests.displays }, layout: KeyboardLayout.ansiStroke)
    }

    func count(_ events: [InputEvent], _ matches: (InputEvent) -> Bool) -> Int { events.filter(matches).count }
    func isDown(_ event: InputEvent) -> Bool { if case .mouseDown = event { return true } else { return false } }
    func isUp(_ event: InputEvent) -> Bool { if case .mouseUp = event { return true } else { return false } }
    func isDrag(_ event: InputEvent) -> Bool { if case .mouseDrag = event { return true } else { return false } }

    @Test func eachStrokeIsDraggedFromItsFirstPointToItsLastWithTheButtonDown() async throws {
        let sink = RecordingSink()
        let line = [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100)]
        let bend = [CGPoint(x: 200, y: 200), CGPoint(x: 200, y: 260), CGPoint(x: 260, y: 260)]
        try await controller(sink).draw([line, bend])
        let actions = sink.actions
        // 60 points across in steps of 3, then down 60 and across 60 round a corner.
        var expected: [InputEvent] = [.mouseMove(line[0]), .mouseDown(line[0], .left, click: 1)]
        expected += (1...20).map { .mouseDrag(CGPoint(x: 100 + CGFloat($0) * 3, y: 100), .left) }
        expected += [.mouseUp(line[1], .left, click: 1), .mouseMove(bend[0]), .mouseDown(bend[0], .left, click: 1)]
        expected += (1...20).map { .mouseDrag(CGPoint(x: 200, y: 200 + CGFloat($0) * 3), .left) }
        expected += (1...20).map { .mouseDrag(CGPoint(x: 200 + CGFloat($0) * 3, y: 260), .left) }
        expected.append(.mouseUp(bend[2], .left, click: 1))
        #expect(actions == expected)
    }

    @Test func aOnePointStrokeIsADot() async throws {
        let sink = RecordingSink()
        let mac = controller(sink)
        let p = CGPoint(x: 700, y: 400)
        try await mac.draw([[p]])
        // A click draws nothing in many apps: the pointer is dragged one point away and back.
        #expect(sink.actions == [
            .mouseMove(p), .mouseDown(p, .left, click: 1), .mouseDrag(CGPoint(x: 701, y: 400), .left), .mouseDrag(p, .left),
            .mouseUp(p, .left, click: 1),
        ])
        // At the right-hand edge of a display the point to its right is off the screen: it goes left instead.
        let edge = CGPoint(x: 1495.5, y: 400)
        let other = RecordingSink()
        try await controller(other).draw([[edge, edge]])
        #expect(other.actions.contains(.mouseDrag(CGPoint(x: 1494.5, y: 400), .left)))
        #expect(count(other.actions, isDown) == 1 && count(other.actions, isUp) == 1)
    }

    @Test func aDrawingThatLeavesTheScreenIsRefusedBeforeAnythingIsPosted() async {
        let sink = RecordingSink()
        let mac = controller(sink)
        let onMain = CGPoint(x: 100, y: 500)
        // Below the left-hand displays and left of the main one: a hole in the arrangement.
        let inTheHole = CGPoint(x: -1000, y: 500)
        let onTheLeft = CGPoint(x: -1000, y: -500)
        /// What the controller says when asked to draw `strokes`; empty if it draws them.
        func refusal(_ strokes: [[CGPoint]]) async -> String {
            do {
                try await mac.draw(strokes)
                return ""
            } catch {
                return "\(error)"
            }
        }
        let said = "Part of the drawing is off the screen"
        #expect(await refusal([[onMain, CGPoint(x: 200, y: 500)], [inTheHole, onMain]]) == said)
        // Both ends are on a display, but the line between them crosses the hole.
        #expect(await refusal([[onMain, onTheLeft]]) == said)
        // A point that is not a number is refused, not skipped.
        #expect(await refusal([[onMain, CGPoint(x: CGFloat.nan, y: 500), CGPoint(x: 200, y: 500)]]) == said)
        #expect(await refusal([[onMain, CGPoint(x: CGFloat.infinity, y: 500)]]) == said)
        #expect(sink.events.isEmpty)
    }

    @Test func cancellingMidStrokeLetsTheButtonGoWhereThePointerIs() async {
        let sink = RecordingSink()
        let mac = controller(sink)
        // 1 000 points across: 334 points to drag through, then a second stroke.
        let long = [CGPoint(x: 100, y: 300), CGPoint(x: 1100, y: 300)]
        let second = [CGPoint(x: 100, y: 400), CGPoint(x: 300, y: 400)]
        let canceller = Canceller()
        sink.afterEach = { count in if count == 40 { canceller.cancel() } }
        let task = Task { try await mac.draw([long, second]) }
        canceller.watch(task)
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }

        let actions = sink.actions
        #expect(actions.count < 40)  // it stopped at once, not at the end of the stroke
        #expect(count(actions, isDown) == 1 && count(actions, isUp) == 1)  // the second stroke never began
        // The button came up, and it came up where the pointer had got to: not back at the start of the stroke.
        guard actions.count > 3, case .mouseDrag(let reached, _) = actions[actions.count - 2] else {
            Issue.record("the drag had not begun: \(actions)")
            return
        }
        #expect(reached.x > 110 && reached.x < 1100)
        #expect(actions.last == .mouseUp(reached, .left, click: 1))
    }

    @Test func whenTheMacRefusesAnEventMidStrokeTheButtonIsLetGo() async {
        let sink = RecordingSink()
        sink.failAt = 24  // move, wait, down, wait, then ten points with their waits: the eleventh is refused
        let mac = controller(sink)
        await #expect(throws: MacControlError.self) { try await mac.draw([[CGPoint(x: 100, y: 300), CGPoint(x: 400, y: 300)]]) }
        let actions = sink.actions
        #expect(count(actions, isDrag) == 10)
        #expect(actions.last == .mouseUp(CGPoint(x: 130, y: 300), .left, click: 1))
        #expect(count(actions, isDown) == 1 && count(actions, isUp) == 1)
    }

    @Test func withoutPermissionNothingIsDrawn() async {
        let sink = RecordingSink()
        let mac = controller(sink, trusted: false)
        await #expect { try await mac.draw([[CGPoint(x: 5, y: 5), CGPoint(x: 50, y: 5)]]) } throws: { "\($0)" == "Accessibility permission is off" }
        #expect(sink.events.isEmpty)
    }

    @Test func drawingNothingIsNotAnError() async throws {
        let sink = RecordingSink()
        // No strokes: nothing to do, so nothing to refuse either.
        try await controller(sink, trusted: false).draw([])
        try await controller(sink, trusted: false).draw([[], []])
        #expect(sink.events.isEmpty)
    }
}
