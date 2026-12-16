// The drawing model against a stub transport, and the two pure steps under
// it: SVG path data into points, and a model's reply into strokes that fit a
// canvas. The replies here are shaped like the ones the models really sent.
// No network.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

private func near(_ a: CGPoint, _ b: CGPoint, _ within: CGFloat = 1e-6) -> Bool { hypot(a.x - b.x, a.y - b.y) <= within }

/// How far `point` is from the nearest place on `line`.
private func distance(from point: CGPoint, to line: [CGPoint]) -> CGFloat {
    var best = CGFloat.infinity
    for (a, b) in zip(line, line.dropFirst()) {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let size = dx * dx + dy * dy
        let share = size > 0 ? min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / size, 0), 1) : 0
        best = min(best, hypot(point.x - a.x - dx * share, point.y - a.y - dy * share))
    }
    return best
}

/// The strokes of path data `d`, read on another thread. Nil if the reader has not finished within five
/// seconds: a reader that never stops then fails one test instead of holding up the whole run.
private func readWithDeadline(_ d: String) -> [[CGPoint]]? {
    final class Box: @unchecked Sendable { var strokes: [[CGPoint]] = [] }
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        box.strokes = SVGPath.strokes(d)
        done.signal()
    }
    return done.wait(timeout: .now() + 5) == .success ? box.strokes : nil
}

private func length(_ strokes: [[CGPoint]]) -> CGFloat {
    strokes.reduce(0) { sum, stroke in sum + zip(stroke, stroke.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }
}

private func bounds(_ strokes: [[CGPoint]]) -> (low: CGPoint, high: CGPoint) {
    let all = strokes.flatMap { $0 }
    return (p(all.map(\.x).min() ?? 0, all.map(\.y).min() ?? 0), p(all.map(\.x).max() ?? 0, all.map(\.y).max() ?? 0))
}

@Suite(.timeLimit(.minutes(1))) struct SVGPathTests {
    @Test func capitalsAreAbsoluteAndSmallLettersRelative() {
        let square = [p(10, 10), p(20, 10), p(20, 20), p(10, 20), p(10, 10)]
        #expect(SVGPath.strokes("M10 10 L20 10 V20 H10 Z") == [square])
        #expect(SVGPath.strokes("m10 10 l10 0 v10 h-10 z") == [square])
        // Numbers after a move, with no letter, are lines.
        #expect(SVGPath.strokes("M10,10 20,10 20,20") == [[p(10, 10), p(20, 10), p(20, 20)]])
        #expect(SVGPath.strokes("m10,10 10,0 0,10") == [[p(10, 10), p(20, 10), p(20, 20)]])
        #expect(SVGPath.strokes("M5 5 L9 5 9 9 5 9") == [[p(5, 5), p(9, 5), p(9, 9), p(5, 9)]])
    }

    @Test func cubicCurvesPassWhereTheArithmeticSaysAndSMirrorsTheControlPoint() {
        // A quarter of the way along the first curve is (1.5625, 5.625) and its middle (5, 7.5). S takes its
        // first control point from the curve before, mirrored: (10, -10), so its middle is (15, -7.5).
        for d in ["M0 0 C0 10 10 10 10 0 S20 -10 20 0", "m0 0 c0 10 10 10 10 0 s10 -10 10 0"] {
            let strokes = SVGPath.strokes(d, step: 0.25)  // 96 pieces each: the quarter and the middle are among them
            #expect(strokes.count == 1)
            let curve = strokes.first ?? []
            #expect(curve.first == p(0, 0) && curve.last == p(20, 0) && curve.contains(p(10, 0)))
            #expect(curve.contains { near($0, p(1.5625, 5.625)) } && curve.contains { near($0, p(5, 7.5)) }, "\(d)")
            #expect(curve.contains { near($0, p(15, -7.5)) }, "\(d)")
        }
        // With no curve just before it, S starts straight from where the pen is: at the very start, and after a line.
        let alone = SVGPath.strokes("M0 0 S10 10 10 0", step: 0.25).first ?? []
        #expect(alone.contains { near($0, p(5, 3.75)) } && alone.last == p(10, 0))
        let afterLine = SVGPath.strokes("M0 0 C0 10 10 10 10 0 L20 0 S30 10 30 0", step: 0.25).first ?? []
        #expect(afterLine.contains { near($0, p(25, 3.75)) } && afterLine.last == p(30, 0))
    }

    @Test func quadraticCurvesPassWhereTheArithmeticSaysAndTMirrorsTheControlPoint() {
        // A quarter of the way: (5, 7.5); the middle: (10, 10); then with the control point mirrored to (30, -20): (30, -10).
        for d in ["M0 0 Q10 20 20 0 T40 0", "m0 0 q10 20 20 0 t20 0"] {
            let curve = SVGPath.strokes(d, step: 0.25).first ?? []
            #expect(curve.first == p(0, 0) && curve.last == p(40, 0) && curve.contains(p(20, 0)))
            #expect(curve.contains { near($0, p(5, 7.5)) } && curve.contains { near($0, p(10, 10)) }, "\(d)")
            #expect(curve.contains { near($0, p(30, -10)) }, "\(d)")
        }
        // After a line T has nothing to mirror: it is a straight line itself.
        let afterLine = SVGPath.strokes("M0 0 Q10 20 20 0 L30 0 T50 0", step: 0.25).first ?? []
        #expect(distance(from: p(40, 0), to: afterLine) < 1e-9 && afterLine.last == p(50, 0))
    }

    @Test func arcsGoRoundTheRightCentreTheRightWay() {
        // Half a circle of radius 10 round the origin. Sweep 1 turns towards +y (down the screen), sweep 0 towards -y.
        let down = SVGPath.strokes("M10 0 A10 10 0 0 1 -10 0", step: 1).first ?? []
        let up = SVGPath.strokes("M10 0 A10 10 0 0 0 -10 0", step: 1).first ?? []
        #expect(down.first == p(10, 0) && down.last == p(-10, 0) && up.last == p(-10, 0))
        #expect(distance(from: p(0, 10), to: down) < 0.01 && distance(from: p(0, -10), to: up) < 0.01)
        for point in down + up { #expect(abs(hypot(point.x, point.y) - 10) < 1e-6) }

        // From (0, 0) to (10, 10) with radius 10: the short way is a quarter turn round (0, 10), the long way three quarters round (10, 0).
        let short = SVGPath.strokes("M0 0 A10 10 0 0 1 10 10", step: 1).first ?? []
        let long = SVGPath.strokes("M0 0 a10 10 0 1 1 10 10", step: 1).first ?? []
        for point in short { #expect(abs(hypot(point.x, point.y - 10) - 10) < 1e-6) }
        for point in long { #expect(abs(hypot(point.x - 10, point.y) - 10) < 1e-6) }
        #expect(distance(from: p(10, -10), to: long) < 0.01 && distance(from: p(20, 0), to: long) < 0.01)
        #expect(long.count > short.count * 2 && long.last == p(10, 10) && short.last == p(10, 10))

        // Sweep 0 from 135 degrees one side of the x axis to 135 degrees the other: a quarter turn through (-10, 0),
        // across the line where angles wrap round, not three quarters of a turn through (10, 0).
        let h = 10 * CGFloat(0.5).squareRoot()
        let wrapped = SVGPath.strokes("M\(-h) \(-h) A10 10 0 0 0 \(-h) \(h)", step: 1).first ?? []
        #expect(distance(from: p(-10, 0), to: wrapped) < 0.01 && distance(from: p(10, 0), to: wrapped) > 5)
        for point in wrapped { #expect(abs(hypot(point.x, point.y) - 10) < 1e-6) }

        // The flags may be written with nothing between them.
        #expect(SVGPath.strokes("M10 0 A10 10 0 01-10 0", step: 1).first == down)
        // An ellipse 20 by 10 turned a quarter is 10 across: it passes (10, 0) on its way down.
        let turned = SVGPath.strokes("M0 -20 A20 10 90 0 1 0 20", step: 1).first ?? []
        #expect(distance(from: p(10, 0), to: turned) < 0.01 && turned.last == p(0, 20))
        // Radii too small to reach are grown until they do: half a circle of radius 10 round (10, 0).
        let grown = SVGPath.strokes("M0 0 A1 1 0 0 1 20 0", step: 1).first ?? []
        for point in grown { #expect(abs(hypot(point.x - 10, point.y) - 10) < 1e-6) }
        #expect(grown.count > 10)
        // No radius: a straight line.
        #expect(SVGPath.strokes("M0 0 A0 5 0 0 1 10 10") == [[p(0, 0), p(10, 10)]])
    }

    @Test func curvesAreCutFineEnoughToLookRoundAndNoFiner() {
        // A curve about 300 long at a step of 2: neighbours about 2 apart.
        let arch = SVGPath.strokes("M0 0 C0 100 100 100 100 0", step: 2).first ?? []
        let gaps = zip(arch, arch.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        #expect((gaps.max() ?? 99) < 3.5 && arch.count > 60)
        // A tiny curve still bends: three points between its ends.
        #expect(SVGPath.strokes("M0 0 Q1 1 2 0", step: 2).first?.count == 5)
        // A huge one is not cut into thousands.
        #expect(SVGPath.strokes("M0 0 C0 9000 9000 9000 9000 0", step: 2).first?.count == 97)
    }

    @Test func everyMoveStartsANewStroke() {
        #expect(SVGPath.strokes("M0 0 L10 0 M20 0 L30 0") == [[p(0, 0), p(10, 0)], [p(20, 0), p(30, 0)]])
        #expect(SVGPath.strokes("M0 0 L10 0 m5 5 l5 0") == [[p(0, 0), p(10, 0)], [p(15, 5), p(20, 5)]])
        // After Z the pen is back where the closed stroke began.
        #expect(SVGPath.strokes("M1 1 L10 1 L10 10 Z L-5 -5") == [[p(1, 1), p(10, 1), p(10, 10), p(1, 1)], [p(1, 1), p(-5, -5)]])
        // A move with nothing drawn from it is no stroke.
        #expect(SVGPath.strokes("M0 0 M5 5 L6 6 M9 9") == [[p(5, 5), p(6, 6)]])
    }

    @Test func numbersWrittenWithoutSpacesAreStillRead() {
        #expect(SVGPath.strokes("M10-5L.5.5") == [[p(10, -5), p(0.5, 0.5)]])
        #expect(SVGPath.strokes("M1e1 2E0L-1.5e+1,+3") == [[p(10, 2), p(-15, 3)]])
        #expect(SVGPath.strokes("  M 0 , 0 \n L 5 5\t") == [[p(0, 0), p(5, 5)]])
    }

    @Test func brokenPathDataKeepsWhatCameBeforeTheBreakAndNeverCrashes() {
        let kept = [[p(0, 0), p(10, 0)]]
        #expect(SVGPath.strokes("M0 0 L10 0 L20 X L30 30") == kept)  // a number is missing
        #expect(SVGPath.strokes("M0 0 L10 0 C1 2 3") == kept)  // cut off inside a curve
        #expect(SVGPath.strokes("M0 0 L10 0 B 5 5 L 20 20") == kept)  // B is not a command
        #expect(SVGPath.strokes("M0 0 L10 0 L1e999 5") == kept)  // not a number a screen has
        #expect(SVGPath.strokes("M0 0 L10 0 A5 5 0 2 0 20 0") == kept)  // an arc's flags are 0 or 1
        // Nothing can be drawn before the first move.
        #expect(SVGPath.strokes("L10 10 L20 20").isEmpty && SVGPath.strokes("10 10 20 20").isEmpty)
        for junk in ["", " ", "Z", "M", "M 1", "M1 1", "A1 1 0 0", "🙂 M0 0 L1 1", "M0 0 Lé", "M0 0 L0 0", "-", ".", "M.e1 5 L1 1"] {
            #expect(SVGPath.strokes(junk).isEmpty, "\(junk)")
        }
    }

    @Test func noPathDataCanKeepTheReaderGoingForEver() {
        // Z reads no numbers, so numbers after it end the path: taken as Z again they would be read for ever.
        guard let closed = readWithDeadline("M0 0 L10 0 Z 5 5 L 7 7") else {
            Issue.record("the reader never finished")
            return
        }
        #expect(closed == [[p(0, 0), p(10, 0), p(0, 0)]])
        #expect(readWithDeadline("M0 0 Z1") == [])
        #expect(readWithDeadline("m1 1 l2 2 z 3 4 5 l9 9") == [[p(1, 1), p(3, 3), p(1, 1)]])
        #expect(readWithDeadline("M0 0 L1 1 ZZZ 9 Z L5 5") == [[p(0, 0), p(1, 1), p(0, 0)]])
    }

    @Test func numbersTooLargeToDoSumsWithNeverStopTheReader() {
        // Each of these is path data made of real numbers; lengths and radii worked out from them are not.
        let wild = [
            "M0 0 C1e308 1e308 -1e308 1e308 5 5", "M0 0 C1e30 0 0 1e30 5 5", "M0 0 Q-1e25 9e24 5 5", "M0 0 Q1e308 -1e308 5 5",
            "M0 0 A1e300 1e300 0 0 1 5 5", "M0 0 A1e-300 1e-300 45 1 0 5 5", "M0 0 A3 3 1e308 0 1 5 5", "M-1e308 0 L1e308 0 S1e308 9 5 5",
        ]
        for d in wild {
            let strokes = SVGPath.strokes(d)
            #expect(strokes.count == 1 && strokes.first?.last == p(5, 5), "\(d)")  // it still ends where it says
            #expect((strokes.first?.count ?? 999) <= 98, "\(d)")
        }
    }

    @Test func aPathWithoutEndIsCutAtSixThousandPoints() {
        let endless = "M0 0 " + String(repeating: "l1 1 ", count: 20_000)
        #expect(SVGPath.strokes(endless).first?.count == 6001)
    }
}

@Suite struct SketchTests {
    let box = CGSize(width: 300, height: 200)
    /// 900 by 600, away from the corner of the screen.
    let canvas = CGRect(x: 100, y: 50, width: 900, height: 600)

    @Test func theSVGIsFoundAmongWordsAndCodeFencesAndItsStrokesKeepTheirOrder() throws {
        let reply = """
            Here is your cat! Each path is one stroke.

            ```svg
            <svg viewBox="0 0 300 200" xmlns="http://www.w3.org/2000/svg">
              <path d="M10 10 L50 10"/>
              <path stroke="black" fill='none' d='M10 20 L50 20' />
              <PATH D="M10 30 L50 30"></PATH>
              <path id="d" stroke-width="2"
                    d="M10 40
                       L50 40"/>
            </svg>
            ```
            I hope you like it.
            """
        #expect(try Sketch.strokes(in: reply, box: box) == [
            [p(10, 10), p(50, 10)], [p(10, 20), p(50, 20)], [p(10, 30), p(50, 30)], [p(10, 40), p(50, 40)],
        ])
        // No <svg> round the paths: still a drawing.
        #expect(try Sketch.strokes(in: "<path d=\"M1 1 L2 2\"/>", box: box) == [[p(1, 1), p(2, 2)]])
    }

    @Test func otherShapesAreReadThoughOnlyPathsAreAskedFor() throws {
        let reply = """
            <svg><line x1="10" y1="20" x2="30" y2="40"/><polyline points="0,0 10,0 10,10"/><polygon points="0 0 10 0 10 10"/>
            <rect x="5" y="6" width="20" height="10"/><circle cx="100" cy="100" r="10"/><ellipse cx="50" cy="50" rx="20" ry="5"/></svg>
            """
        let strokes = try Sketch.strokes(in: reply, box: box)
        try #require(strokes.count == 6)
        #expect(strokes[0] == [p(10, 20), p(30, 40)])
        #expect(strokes[1] == [p(0, 0), p(10, 0), p(10, 10)])
        #expect(strokes[2] == [p(0, 0), p(10, 0), p(10, 10), p(0, 0)])  // a polygon closes
        #expect(strokes[3] == [p(5, 6), p(25, 6), p(25, 16), p(5, 16), p(5, 6)])
        // A circle is a closed ring at its radius; an ellipse reaches its four ends.
        #expect(strokes[4].first == strokes[4].last && strokes[4].count > 12)
        for point in strokes[4] { #expect(abs(hypot(point.x - 100, point.y - 100) - 10) < 1e-6) }
        for end in [p(30, 50), p(70, 50), p(50, 45), p(50, 55)] { #expect(strokes[5].contains { near($0, end, 0.01) }, "\(end)") }
        // Shapes with nothing to them are left out.
        #expect(try Sketch.strokes(in: "<circle r='0'/><rect width='5'/><line/><polyline points='3 3'/><path d='M1 1 L2 2'/>", box: box).count == 1)
    }

    @Test func aReplyWithNoDrawingIsAPlainError() {
        let replies = [
            "", "I'm sorry, I can't draw that.", "<svg></svg>", "<svg><path d=\"\"/></svg>", "<svg><path/></svg>", "<path d='M5 5'/>",
            "{\"strokes\": [[[1, 2], [3, 4]]]}",
        ]
        for reply in replies {
            #expect("\(reply)") { try Sketch.strokes(in: reply, box: box) } throws: { "\($0)" == "The model did not send a drawing. Ask again." }
        }
    }

    @Test func aReplyCutOffMidWayKeepsItsWholeStrokes() throws {
        // What a reply stopped at the token cap looks like: no end to the last path, no </svg>.
        let cut = "<svg viewBox=\"0 0 300 200\"><path d=\"M10 10 L50 10\"/><path d=\"M10 20 L50 20\"/><path d=\"M10 30 L5"
        #expect(try Sketch.strokes(in: cut, box: box) == [[p(10, 10), p(50, 10)], [p(10, 20), p(50, 20)]])
    }

    @Test func numbersFarOutsideTheBoxArePulledBackToWithinOneBoxOfIt() throws {
        let wild = "<path d=\"M-5 10 L310 10\"/><path d=\"M100 100 L1e9 -1e9\"/><path d=\"M-99999 99999 L0 0\"/>"
        let strokes = try Sketch.strokes(in: wild, box: box)
        #expect(strokes[0] == [p(-5, 10), p(310, 10)])  // a little outside is left alone
        #expect(strokes[1] == [p(100, 100), p(600, -200)])
        #expect(strokes[2] == [p(-300, 400), p(0, 0)])
    }

    @Test func aReplyWithAbsurdNumbersInItIsStillDrawnInsideTheCanvas() throws {
        let reply = """
            <svg viewBox="0 0 300 200"><path d="M10 10 L290 190"/><path d="M0 0 C1e308 1e308 -1e308 1e308 5 5"/>
            <path d="M20 20 A1e300 1e300 0 0 1 50 50"/><path d="M0 0 C1e30 0 0 1e30 5 5 Q-1e25 9e24 70 70"/>
            <path d="M-1e308 0 L1e308 0 L100 100"/><circle cx="1e308" cy="-1e308" r="1e308"/></svg>
            """
        let fitted = try Sketch.fit(try Sketch.strokes(in: reply, box: box), into: canvas)
        #expect(fitted.count >= 4)
        let room = canvas.insetBy(dx: 36 - 1e-6, dy: 36 - 1e-6)
        for point in fitted.flatMap({ $0 }) { #expect(room.contains(point), "\(point)") }
    }

    @Test func theBoxHasTheShapeOfTheCanvas() {
        #expect(Sketch.box(for: CGSize(width: 900, height: 600)) == CGSize(width: 300, height: 200))
        #expect(Sketch.box(for: CGSize(width: 500, height: 1000)) == CGSize(width: 150, height: 300))
        #expect(Sketch.box(for: CGSize(width: 4000, height: 100)) == CGSize(width: 300, height: 20))  // never thinner than 20
        #expect(Sketch.box(for: .zero) == CGSize(width: 300, height: 300))
    }

    @Test func theDrawingFillsTheCanvasInsideAMarginAndIsNeverStretched() throws {
        // Twice as wide as high, in a canvas of 3 by 2. The margin is 36 (6 % of 600): the room is 828 by 528.
        let wide = [[p(0, 0), p(200, 0), p(200, 100), p(0, 100), p(0, 0)]]
        let fitted = bounds(try Sketch.fit(wide, into: canvas))
        #expect(near(fitted.low, p(136, 143)) && near(fitted.high, p(964, 557)))  // full width, centred up and down
        #expect(abs((fitted.high.x - fitted.low.x) / (fitted.high.y - fitted.low.y) - 2) < 1e-9)

        // Ten times as high as wide: full height, centred left to right.
        let tall = bounds(try Sketch.fit([[p(50, 0), p(60, 0), p(60, 100), p(50, 100), p(50, 0)]], into: canvas))
        #expect(near(tall.low, p(523.6, 86)) && near(tall.high, p(576.4, 614)))
        // Where in the box it was drawn does not matter, only its shape.
        let moved = wide.map { $0.map { p($0.x + 77, $0.y - 31) } }
        #expect(near(bounds(try Sketch.fit(moved, into: canvas)).low, p(136, 143)))
    }

    @Test func everyPointIsInsideTheCanvasWhateverIsSent() throws {
        let canvases = [canvas, CGRect(x: -1500, y: -900, width: 400, height: 300), CGRect(x: 0, y: 0, width: 80, height: 2000)]
        let drawings: [[[CGPoint]]] = [
            [[p(-1e6, 5), p(1e6, 7)], [p(3, -1e7), p(4, 1e7)]],
            [[p(0, 0), p(1e-9, 1e-9)]],
            [[p(5, 5), p(5, 5)], [p(1, 1), p(2, 1)]],
            [[p(0, 0), p(100, 0)]],  // flat: it has no height to fit
            [[p(7, 0), p(7, 100)]],
            [[p(0.1, 0.2), p(299.7, 199.9), p(13.37, 150.01)]],
            [[p(-1e308, 0), p(1e308, 0)], [p(0, 0), p(10, 10)]],
            [[p(CGFloat.nan, 0), p(0, 0), p(CGFloat.infinity, 5), p(10, 10)]],
        ]
        for canvas in canvases {
            let margin = min(canvas.width, canvas.height) * 0.06
            let room = canvas.insetBy(dx: margin - 1e-6, dy: margin - 1e-6)
            for drawing in drawings {
                let fitted = try Sketch.fit(drawing, into: canvas)
                #expect(!fitted.isEmpty)
                for point in fitted.flatMap({ $0 }) {
                    #expect(room.contains(point), "\(point) is outside \(canvas)")
                }
            }
        }
    }

    @Test func tooManyStrokesAreCutFromTheEnd() throws {
        // Stroke n is (n + 1) / 10 wide, so the ones that were kept can be told apart.
        let many = (0..<200).map { [p(0, CGFloat($0)), p((CGFloat($0) + 1) / 10, CGFloat($0))] }
        let fitted = try Sketch.fit(many, into: canvas)
        try #require(fitted.count == 60)
        // The first sixty are 6 wide and 59 high together: the scale is 528 / 59.
        #expect(abs(length([fitted[0]]) - 0.1 * 528 / 59) < 1e-6 && abs(length([fitted[59]]) - 6 * 528.0 / 59) < 1e-6)
    }

    @Test func aDrawingWithTooMuchLineIsCutWhereTheLimitFalls() throws {
        // Forty strokes right across the room, 828 each: 33 120 points of line. The limit is 8 x (900 + 600) = 12 000.
        let scribble = (0..<40).map { [p(0, CGFloat($0)), p(300, CGFloat($0))] }
        let fitted = try Sketch.fit(scribble, into: canvas)
        #expect(abs(length(fitted) - 12_000) < 1e-6)
        #expect(fitted.count == 15)  // fourteen whole strokes and the start of the fifteenth
    }

    @Test func neighbouringPointsAreNeverMoreThanSixApartAndCornersStayWhereTheyWere() throws {
        let fitted = try Sketch.fit([[p(0, 0), p(300, 0), p(300, 200)]], into: canvas)
        let stroke = try #require(fitted.first)
        let gaps = zip(stroke, stroke.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        #expect((gaps.max() ?? 99) <= 6 + 1e-9 && (gaps.min() ?? 0) > 5)
        let corners = [p(154, 86), p(946, 86), p(946, 614)]
        #expect(stroke.first == corners[0] && stroke.last == corners[2] && stroke.contains(corners[1]))
        for point in stroke { #expect(distance(from: point, to: corners) < 1e-9) }
    }

    @Test func aCanvasTooSmallOrNotARectangleIsRefused() throws {
        let line = [[p(0, 0), p(10, 10)]]
        let bad = [
            CGRect.zero, CGRect(x: 0, y: 0, width: 79, height: 500), CGRect(x: 0, y: 0, width: 500, height: 40), CGRect.null,
            CGRect(x: CGFloat.nan, y: 0, width: 500, height: 500), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 500),
        ]
        for canvas in bad {
            #expect("\(canvas)") { try Sketch.fit(line, into: canvas) } throws: {
                "\($0)" == "The space to draw in is too small. Make the window bigger, then ask again."
            }
        }
        #expect(throws: Never.self) { try Sketch.fit(line, into: CGRect(x: 0, y: 0, width: 80, height: 80)) }
        // Nor is anything drawn in a space larger than any desk of displays: its points could not even be counted.
        for canvas in [CGRect(x: 0, y: 0, width: 1e300, height: 500), CGRect(x: 0, y: 0, width: 500, height: 100_001)] {
            #expect("\(canvas)") { try Sketch.fit(line, into: canvas) } throws: {
                "\($0)" == "The space to draw in is larger than any screen. Bring the drawing window to the front, then ask again."
            }
        }
        #expect(throws: Never.self) { try Sketch.fit(line, into: CGRect(x: -40_000, y: 0, width: 100_000, height: 3000)) }
        // A rectangle given from its far corner is the same rectangle.
        #expect(try Sketch.fit(line, into: CGRect(x: 1000, y: 650, width: -900, height: -600)) == Sketch.fit(line, into: canvas))
        // Nothing to draw is said, not drawn.
        #expect { try Sketch.fit([], into: canvas) } throws: { "\($0)" == "The model did not send a drawing. Ask again." }
        #expect(throws: DrawError.self) { try Sketch.fit([[p(1, 1)], [p(2, 2), p(2, 2)]], into: canvas) }
    }
}

/// A house as Claude Opus 5.5 drew it on 15 Dec 2026, with words round it that it did not send.
private let houseReply = """
    Here is the drawing:
    <svg viewBox="0 0 300 200"><path d="M60 95 L60 185 L240 185 L240 95"/><path d="M40 100 L150 20 L260 100"/><path d="M130 185 L130 130 L170 130 L170 185"/><path d="M80 115 L110 115 L110 145 L80 145 Z"/><path d="M190 115 C200 105 215 105 220 115"/></svg>
    """

struct ArtistRig {
    let aws = FakeAWS()
    let bedrock: StubBedrock
    /// What this run has learned about the Regions (each rig starts knowing nothing).
    let models = VisionModels()

    init(_ answers: (Int, String)...) {
        bedrock = StubBedrock(answers)
        bedrock.offered += [
            ("us.anthropic.claude-opus-5-5", ["us-east-1", "us-east-2", "us-west-2"]), ("global.anthropic.claude-opus-5-5", ["us-east-1"]),
            ("us.anthropic.claude-sonnet-5-5", ["us-east-1", "us-east-2", "us-west-2"]), ("global.anthropic.claude-sonnet-5-5", ["us-east-1"]),
        ]
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
    }

    func artist(_ model: String = BedrockArtist.defaultModel, region: String = "us-east-1") -> BedrockArtist {
        let bedrock = bedrock
        return BedrockArtist(
            settings: AWSSettings(region: region), model: model, resolver: aws.resolver(), transport: { try await bedrock.send($0) },
            models: models)
    }
}

@Suite(.timeLimit(.minutes(1))) struct BedrockArtistTests {
    let canvas = CGRect(x: 280, y: 160, width: 900, height: 600)

    @Test func aDrawingIsOneSignedConverseRequestAndItsStrokesComeBackInsideTheCanvas() async throws {
        let rig = ArtistRig(StubBedrock.says(houseReply))
        let strokes = try await rig.artist().strokes(for: "a house", in: canvas)

        // Five paths, five strokes, in the order they were listed: walls, roof, door, window, arch.
        try #require(strokes.count == 5)
        let room = canvas.insetBy(dx: 36 - 1e-6, dy: 36 - 1e-6)
        for point in strokes.flatMap({ $0 }) { #expect(room.contains(point)) }
        // The drawing is 220 by 165 in the box; the room is 828 by 528: the scale is 3.2 and it stands on the bottom margin.
        #expect(near(strokes[0][0], p(442, 436)) && near(strokes[0].last ?? .zero, p(1018, 436)))
        #expect(near(strokes[1][0], p(378, 452)) && strokes[1].contains { near($0, p(730, 196)) })  // the roof's left end and its top
        #expect(near(strokes[3].first ?? .zero, strokes[3].last ?? p(1, 1)))  // the window is closed

        try #require(rig.bedrock.requests.count == 1)
        let request = rig.bedrock.requests[0]
        #expect(request.url?.absoluteString == "https://bedrock-runtime.us-east-1.amazonaws.com/model/us.anthropic.claude-opus-5-5/converse")
        #expect(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(request.timeoutInterval == 30)  // the user is waiting on a voice call
        let authorization = try #require(request.value(forHTTPHeaderField: "authorization"))
        #expect(authorization.hasPrefix("AWS4-HMAC-SHA256 Credential=\(exampleKey)/") && authorization.contains("/us-east-1/bedrock/aws4_request"))
        // The signature is the one AWS will compute for these very bytes.
        let again = SigV4.signHeaders(
            method: "POST", url: request.url!.absoluteString, headers: ["content-type": "application/json"], body: request.httpBody!,
            credentials: exampleCredentials, region: "us-east-1", service: "bedrock",
            now: Date(timeIntervalSince1970: try #require(amzTime(request.value(forHTTPHeaderField: "x-amz-date")))))
        #expect(again["authorization"] == authorization)

        let body = rig.bedrock.body()
        let content = try #require(body["messages"]?.array?.first?["content"]?.array)
        #expect(content.count == 1 && body["messages"]?.array?.count == 1)  // words only: no picture goes with it
        let prompt = rig.bedrock.prompt()
        #expect(prompt.hasPrefix("Draw this as a simple line drawing: a house\n"))
        #expect(prompt.contains("<svg viewBox=\"0 0 300 200\">") && prompt.contains("Fill most of the 300 by 200 box"))
        #expect(body["system"]?.array?.first?["text"]?.string?.contains("line drawings") == true)
        // Always capped, and never a temperature: these models refuse one.
        #expect(body["inferenceConfig"] == ["maxTokens": 2000])
    }

    @Test func theModelIsAskedForABoxTheShapeOfTheCanvas() async throws {
        let rig = ArtistRig(StubBedrock.says(houseReply))
        let tall = CGRect(x: 0, y: 0, width: 400, height: 800)
        let strokes = try await rig.artist().strokes(for: "a house", in: tall)
        #expect(rig.bedrock.prompt().contains("<svg viewBox=\"0 0 150 300\">") && rig.bedrock.prompt().contains("the 150 by 300 box"))
        for point in strokes.flatMap({ $0 }) { #expect(tall.contains(point)) }
    }

    @Test func eachModelIsKeptFromThinkingTheWayItAccepts() async throws {
        // Seen live: each of the three refuses the other two's switch with HTTP 400.
        let wanted: [(String, JSONValue?)] = [
            ("anthropic.claude-opus-5-5", ["output_config": ["effort": "low"]]),
            ("us.anthropic.claude-opus-5-5", ["output_config": ["effort": "low"]]),
            ("anthropic.claude-sonnet-5-5", ["thinking": ["type": "between_tools"]]),
            ("global.anthropic.claude-sonnet-5-5", ["thinking": ["type": "between_tools"]]),
            ("anthropic.claude-haiku-5-5", ["thinking": ["type": "disabled"]]),
            ("amazon.nova-pro-v1:0", nil),
        ]
        for (model, fields) in wanted {
            let rig = ArtistRig(StubBedrock.says(houseReply))
            _ = try await rig.artist(model).strokes(for: "a house", in: canvas)
            #expect(rig.bedrock.body()["additionalModelRequestFields"] == fields, "\(model)")
            #expect(rig.bedrock.body()["inferenceConfig"] == ["maxTokens": 2000], "\(model)")
        }
    }

    @Test func theDefaultModelIsCalledThroughTheProfileOfTheRegion() async throws {
        #expect(BedrockArtist.defaultModel == "anthropic.claude-opus-5-5")  // a base id: no geography in it
        let unnamed = ArtistRig(StubBedrock.says(houseReply))
        _ = try await unnamed.artist("").strokes(for: "a house", in: canvas)  // no model named: the default
        #expect(unnamed.bedrock.called() == "us.anthropic.claude-opus-5-5")
        let europe = ArtistRig(StubBedrock.says(houseReply))
        europe.bedrock.offered = [("eu.anthropic.claude-opus-5-5", ["eu-central-1", "eu-north-1", "eu-west-1"]), ("global.anthropic.claude-opus-5-5", ["eu-north-1"])]
        let artist = europe.artist(region: "eu-north-1")
        _ = try await artist.strokes(for: "a house", in: canvas)
        _ = try await artist.strokes(for: "a cat", in: canvas)
        #expect(europe.bedrock.called(0) == "eu.anthropic.claude-opus-5-5" && europe.bedrock.called(1) == "eu.anthropic.claude-opus-5-5")
        #expect(europe.bedrock.requests.first?.url?.host == "bedrock-runtime.eu-north-1.amazonaws.com")
        #expect(europe.bedrock.listings.count == 1)  // the Region is asked once
        #expect(await artist.resolvedModel() == "eu.anthropic.claude-opus-5-5")

        // This identity may not list inference profiles: the geography each Region was seen to use.
        let denied = ArtistRig(StubBedrock.says(houseReply))
        denied.bedrock.listStatus = 403
        _ = try await denied.artist(region: "ap-northeast-1").strokes(for: "a house", in: canvas)
        _ = try await denied.artist("anthropic.claude-sonnet-5-5", region: "us-west-2").strokes(for: "a house", in: canvas)
        _ = try await denied.artist("eu.anthropic.claude-opus-5-5", region: "eu-north-1").strokes(for: "a house", in: canvas)
        _ = try await denied.artist("mistral.pixtral-large-2502-v1:0", region: "eu-north-1").strokes(for: "a house", in: canvas)
        #expect(denied.bedrock.called(0) == "jp.anthropic.claude-opus-5-5")
        #expect(denied.bedrock.called(1) == "us.anthropic.claude-sonnet-5-5")
        #expect(denied.bedrock.called(2) == "eu.anthropic.claude-opus-5-5")  // an id that names its geography: as given
        #expect(denied.bedrock.called(3) == "mistral.pixtral-large-2502-v1:0")  // a model nobody measured: as given
    }

    @Test func whatWasAskedForIsSentOnOneLineAndCutShort() async throws {
        let rig = ArtistRig(StubBedrock.says(houseReply))
        _ = try await rig.artist().strokes(for: "  a cat\n\twearing   a hat \n", in: canvas)
        #expect(rig.bedrock.prompt().hasPrefix("Draw this as a simple line drawing: a cat wearing a hat\n\nAnswer with one SVG"))
        // Someone talks for a minute: the first 200 characters are the subject.
        _ = try await rig.artist().strokes(for: String(repeating: "a very long dog ", count: 100), in: canvas)
        let first = rig.bedrock.prompt(1).components(separatedBy: "\n")[0]
        #expect(first.count == "Draw this as a simple line drawing: ".count + 200 && first.hasSuffix("a very long dog a very l"))
    }

    @Test func nothingToDrawOrNowhereToDrawItIsSaidBeforeTheModelIsAsked() async {
        let rig = ArtistRig(StubBedrock.says(houseReply))
        for nothing in ["", "   ", "\n\t"] {
            await #expect { try await rig.artist().strokes(for: nothing, in: canvas) } throws: { "\($0)" == "Say what to draw." }
        }
        await #expect { try await rig.artist().strokes(for: "a cat", in: CGRect(x: 0, y: 0, width: 50, height: 50)) } throws: {
            "\($0)" == "The space to draw in is too small. Make the window bigger, then ask again."
        }
        #expect(rig.bedrock.requests.isEmpty && rig.bedrock.listings.isEmpty)
    }

    @Test func aReplyThatIsNoDrawingIsSaidInPlainWords() async {
        func failure(_ answer: (Int, String)) async -> String {
            do {
                _ = try await ArtistRig(answer).artist().strokes(for: "a cat", in: canvas)
                return ""
            } catch {
                return (error as? DrawError)?.description ?? "not a DrawError: \(error)"
            }
        }
        #expect(await failure(StubBedrock.says("I'm sorry, I can't draw that.")) == "The model did not send a drawing. Ask again.")
        #expect(await failure(StubBedrock.says("")) == "The model did not send a drawing. Ask again.")
        #expect(await failure((200, "not json")) == "Bedrock answered with data that could not be read. Try again in a moment.")
        #expect(await failure((200, "{\"output\": {}}")) == "Bedrock answered with data that could not be read. Try again in a moment.")
    }

    @Test func anErrorIsNeverLongerThanCanBeShownWhole() {
        // The AWS CLI's own words can be added to an error; however long they are, the fix still fits.
        let long = DrawError("No AWS sign-in was found. " + String(repeating: "The AWS CLI said a great many words. ", count: 20))
        #expect(long.description.count <= SonicText.maxMessage && long.description.hasPrefix("No AWS sign-in was found."))
        #expect(DrawError("Say what to draw.").description == "Say what to draw." && "\(DrawError.noSubject)" == "Say what to draw.")
        #expect(DrawError.noSubject.errorDescription == "Say what to draw.")
    }

    @Test func aReplyCutAtTheTokenCapStillDrawsItsWholeStrokes() async throws {
        let cut = "<svg viewBox=\"0 0 300 200\"><path d=\"M10 10 L250 10\"/><path d=\"M10 20 L250 150\"/><path d=\"M10 30 L5"
        let strokes = try await ArtistRig(StubBedrock.says(cut, stop: "max_tokens")).artist().strokes(for: "a cat", in: canvas)
        #expect(strokes.count == 2)
    }

    @Test func failuresAreSaidInPlainWordsWithTheFix() async throws {
        func failure(_ status: Int, _ body: String, model: String = BedrockArtist.defaultModel) async -> String {
            do {
                _ = try await ArtistRig((status, body)).artist(model).strokes(for: "a cat", in: canvas)
                return ""
            } catch {
                return (error as? DrawError)?.description ?? "not a DrawError: \(error)"
            }
        }
        let denied = await failure(403, #"{"message": "User: arn:aws:sts::111122223333:assumed-role/x is not authorized to perform: bedrock:InvokeModel"}"#)
        #expect(denied.hasPrefix("AWS refused the drawing.") && denied.contains("aws sso login") && denied.contains("bedrock:InvokeModel on anthropic.claude-opus-5-5"))
        let noAccess = await failure(403, #"{"message": "You don't have access to the model with the specified model ID."}"#)
        #expect(noAccess.hasPrefix("This AWS account cannot use anthropic.claude-opus-5-5 yet.") && noAccess.contains("request access"))
        let unknown = await failure(400, #"{"message": "The provided model identifier is invalid."}"#, model: "us.amazon.nova-9")
        #expect(unknown == "Bedrock in us-east-1 does not offer the drawing model 'us.amazon.nova-9'. Choose another model or Region in the settings.")
        let busy = await failure(429, #"{"message": "Too many requests, please wait before trying again."}"#)
        #expect(busy == "Bedrock is busy (too many requests for anthropic.claude-opus-5-5). Try again in a moment.")
        let broken = await failure(500, "<html>oops</html>")
        #expect(broken == "Bedrock had a problem (HTTP 500). Try again in a moment.")
        let rejected = await failure(400, #"{"message": "The model returned the following errors: `thinking.type.disabled` is not supported for account 111122223333."}"#)
        #expect(rejected == "Bedrock rejected the drawing: The model returned the following errors: `thinking.type.disabled` is not supported for account <account>.")
        for said in [denied, noAccess, unknown, busy, broken, rejected] {
            #expect(!said.isEmpty && said.count <= SonicText.maxMessage && !said.contains("111122223333"), "\(said)")
        }

        let offline = ArtistRig(StubBedrock.says(houseReply))
        offline.bedrock.failure = URLError(.notConnectedToInternet)
        await #expect { try await offline.artist(region: "us-west-2").strokes(for: "a cat", in: canvas) } throws: {
            "\($0)" == "Cannot reach bedrock-runtime.us-west-2.amazonaws.com. Check the network connection, then try again."
        }
        offline.bedrock.failure = URLError(.timedOut)
        await #expect { try await offline.artist().strokes(for: "a cat", in: canvas) } throws: {
            "\($0)" == "The drawing took too long to come back from bedrock-runtime.us-east-1.amazonaws.com. Try again, or ask for something simpler."
        }
    }

    @Test func refusedCredentialsAreLookedUpAgainOnceAndNoSignInIsSaidSo() async throws {
        // The cached temporary keys ran out: fresh ones are fetched and the drawing is asked for again.
        let bedrock = StubBedrock([(403, #"{"message": "The security token included in the request is expired"}"#), StubBedrock.says(houseReply)])
        let aws = FakeAWS()
        let counter = Counter()
        aws.cli { _ in CLIOutput(status: 0, stdout: #"{"AccessKeyId": "ASIA\#(counter.next())EXAMPLE", "SecretAccessKey": "s"}"#, stderr: "") }
        let artist = BedrockArtist(settings: AWSSettings(), model: "us.anthropic.claude-opus-5-5", resolver: aws.resolver(), transport: { try await bedrock.send($0) })
        #expect(try await artist.strokes(for: "a house", in: canvas).count == 5)
        try #require(aws.calls.count == 2 && bedrock.requests.count == 2)
        #expect(bedrock.requests[0].value(forHTTPHeaderField: "authorization")?.contains("ASIA0EXAMPLE") == true)
        #expect(bedrock.requests[1].value(forHTTPHeaderField: "authorization")?.contains("ASIA1EXAMPLE") == true)

        // Refused again with fresh keys: said once, not asked for ever.
        let always = StubBedrock([(403, #"{"message": "not authorized"}"#)])
        let stubborn = BedrockArtist(settings: AWSSettings(), model: "us.anthropic.claude-opus-5-5", resolver: aws.resolver(), transport: { try await always.send($0) })
        await #expect(throws: DrawError.self) { try await stubborn.strokes(for: "a house", in: canvas) }
        #expect(always.requests.count == 2)
        // A busy service is not a sign-in fault: asked once.
        let busy = StubBedrock([(429, #"{"message": "Too many requests"}"#)])
        let waiting = BedrockArtist(settings: AWSSettings(), model: "us.anthropic.claude-opus-5-5", resolver: aws.resolver(), transport: { try await busy.send($0) })
        await #expect(throws: DrawError.self) { try await waiting.strokes(for: "a house", in: canvas) }
        #expect(busy.requests.count == 1)

        let nobody = BedrockArtist(settings: AWSSettings(), model: "us.anthropic.claude-opus-5-5", resolver: FakeAWS().resolver(), transport: { try await always.send($0) })
        await #expect { try await nobody.strokes(for: "a house", in: canvas) } throws: { error in
            error is DrawError && "\(error)".contains("aws sso login") && always.requests.count == 2  // nothing was sent
        }
    }

    @Test func stoppingWhileTheModelDrawsIsACancellationNotANetworkFault() async {
        // Bedrock takes its time; the user presses Esc twice meanwhile.
        let (asked, signal) = AsyncStream<Void>.makeStream()
        let aws = FakeAWS()
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        let artist = BedrockArtist(settings: AWSSettings(), model: "us.anthropic.claude-opus-5-5", resolver: aws.resolver()) { request in
            guard request.url?.host?.hasPrefix("bedrock-runtime") == true else { return (Data("{}".utf8), 403) }
            signal.yield()
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return (Data(), 200)
        }
        let task = Task { try await artist.strokes(for: "a cat", in: canvas) }
        for await _ in asked { break }
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
    }
}

/// Asks the real models. Skipped unless SUPERSONIC_LIVE_AWS is set, with an AWS sign-in in the environment:
///
///   SUPERSONIC_LIVE_AWS=1 swift test --filter SonicKitTests.LiveArtistChecks
///
/// It calls Amazon Bedrock four times and touches nothing on the Mac.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_AWS"] != nil), .timeLimit(.minutes(3)))
struct LiveArtistChecks {
    let canvas = CGRect(x: 280, y: 160, width: 900, height: 600)
    var region: String { ProcessInfo.processInfo.environment["AWS_REGION"] ?? "us-east-1" }

    @Test func theDefaultModelDrawsACatThatFillsTheCanvas() async throws {
        let artist = BedrockArtist(settings: AWSSettings(region: region))
        let began = Date()
        let strokes = try await artist.strokes(for: "a cat", in: canvas)
        print("LIVE | \(await artist.resolvedModel()) drew a cat in \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(strokes.count) strokes")
        #expect(strokes.count >= 6 && strokes.count <= Sketch.mostStrokes)
        for point in strokes.flatMap({ $0 }) { #expect(canvas.contains(point)) }
        let drawn = bounds(strokes)
        #expect(drawn.high.y - drawn.low.y > 400 || drawn.high.x - drawn.low.x > 600)
    }

    /// Each model refuses the settings of the others: this is the check that each still takes its own.
    @Test(arguments: BedrockArtist.measured) func eachMeasuredModelAcceptsItsRequestAndDraws(model: String) async throws {
        let strokes = try await BedrockArtist(settings: AWSSettings(region: region), model: model).strokes(for: "a house", in: canvas)
        #expect(strokes.count >= 4)
        for point in strokes.flatMap({ $0 }) { #expect(canvas.contains(point)) }
    }
}
