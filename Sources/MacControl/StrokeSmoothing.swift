// From the few points that describe a stroke to the many a mouse is dragged
// through. A curve is laid through the waypoints (a centripetal Catmull-Rom
// spline: it passes through every waypoint and never loops or overshoots
// between two that are close together) and cut into steps of one length, so
// the pointer moves at a steady speed whatever the spacing of the waypoints.
// Pure: nothing here touches the Mac.
import CoreGraphics
import Foundation

enum StrokeSmoothing {
    /// A turn sharper than this many degrees is a corner and stays one: the
    /// corner of a house must not come out round. Gentler turns are smoothed.
    static let cornerDegrees: CGFloat = 60
    /// A stroke that ends this close to where it began is a closed loop.
    static let closedWithin: CGFloat = 0.5

    /// The points to drag through for one stroke: the first waypoint, then
    /// points `spacing` apart or a little less along the curve, ending on the
    /// last waypoint. Never more than `limit` points: a longer stroke gets
    /// longer steps. Between waypoints far apart the curve can swing a point
    /// or two outside them, so whoever posts these checks every one, not just the waypoints.
    static func samples(through waypoints: [CGPoint], spacing: CGFloat, limit: Int) -> [CGPoint] {
        let points = distinct(waypoints)
        guard let first = points.first, let last = points.last else { return [] }
        guard points.count > 1 else { return [first] }
        let limit = max(2, limit)

        // Cut the stroke at its corners; each run between two corners is smoothed by itself.
        var cuts = [0]
        for index in 1..<(points.count - 1) where isCorner(points[index - 1], points[index], points[index + 1]) { cuts.append(index) }
        cuts.append(points.count - 1)
        // A closed loop runs smoothly through the place where it starts and ends, unless that place is a corner.
        let closed = points.count > 3 && distance(first, last) <= closedWithin
        let smoothJoin = closed && !isCorner(points[points.count - 2], first, points[1])
        var runs: [[CGPoint]] = []
        for (from, to) in zip(cuts, cuts.dropFirst()) {
            // The curve needs a point before its first and after its last to know which way it is heading.
            let before = from == 0 && smoothJoin ? points[points.count - 2] : mirror(points[from + 1], in: points[from])
            let after = to == points.count - 1 && smoothJoin ? points[1] : mirror(points[to - 1], in: points[to])
            runs.append(curve(through: Array(points[from...to]), before: before, after: after))
        }

        var step = max(spacing, 0.1)
        let lengths = runs.map(length)
        let total = lengths.reduce(0, +)
        if 1 + lengths.reduce(0, { $0 + pieces($1, step: step) }) > limit {
            if runs.count < limit - 1 {
                step = total / CGFloat(limit - 1 - runs.count)
            } else {
                // More corners than points allowed: follow the line as one run.
                runs = [runs.enumerated().flatMap { $0.offset == 0 ? $0.element : Array($0.element.dropFirst()) }]
                step = total / CGFloat(limit - 1)
            }
        }
        var out = [first]
        for run in runs {
            let wanted = runs.count == 1 ? min(pieces(length(run), step: step), limit - 1) : pieces(length(run), step: step)
            out += divided(run, into: wanted)
        }
        return out
    }

    // MARK: The curve

    /// Fine points along the curve through `points`, from the first to the last.
    private static func curve(through points: [CGPoint], before: CGPoint, after: CGPoint) -> [CGPoint] {
        var out = [points[0]]
        for index in 0..<(points.count - 1) {
            let p0 = index == 0 ? before : points[index - 1]
            let (p1, p2) = (points[index], points[index + 1])
            let p3 = index + 2 < points.count ? points[index + 2] : after
            // About a point apart: fine enough to measure length along.
            let parts = Int(min(max(distance(p1, p2).rounded(.up), 2), 256))
            for part in 1..<parts { out.append(centripetal(p0, p1, p2, p3, at: CGFloat(part) / CGFloat(parts))) }
            out.append(p2)
        }
        return out
    }

    /// The point a share `t` of the way from `p1` to `p2` on the centripetal
    /// Catmull-Rom curve through all four (Barry and Goldman's form: each
    /// knot is the square root of the distance after the one before).
    private static func centripetal(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, at t: CGFloat) -> CGPoint {
        let t0: CGFloat = 0
        let t1 = t0 + max(distance(p0, p1).squareRoot(), 1e-6)
        let t2 = t1 + max(distance(p1, p2).squareRoot(), 1e-6)
        let t3 = t2 + max(distance(p2, p3).squareRoot(), 1e-6)
        let time = t1 + (t2 - t1) * t
        func blend(_ a: CGPoint, _ b: CGPoint, _ from: CGFloat, _ to: CGFloat) -> CGPoint {
            let share = (time - from) / (to - from)
            return CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share)
        }
        let a1 = blend(p0, p1, t0, t1)
        let a2 = blend(p1, p2, t1, t2)
        let a3 = blend(p2, p3, t2, t3)
        let b1 = blend(a1, a2, t0, t2)
        let b2 = blend(a2, a3, t1, t3)
        return blend(b1, b2, t1, t2)
    }

    // MARK: Even steps

    /// How many steps of at most `step` cover `length`.
    private static func pieces(_ length: CGFloat, step: CGFloat) -> Int {
        // Capped before it is made a whole number: waypoints absurdly far apart must not stop the app.
        guard length.isFinite else { return 1 }
        return max(1, Int(min((length / step).rounded(.up), 1e9)))
    }

    /// The ends of `count` equal steps along `line`, its first point left out and its last point exact.
    private static func divided(_ line: [CGPoint], into count: Int) -> [CGPoint] {
        guard let last = line.last, count > 0 else { return [] }
        let step = length(line) / CGFloat(count)
        var out: [CGPoint] = []
        var walked: CGFloat = 0
        var next = step
        for (a, b) in zip(line, line.dropFirst()) {
            let piece = distance(a, b)
            while out.count < count - 1, piece > 0, walked + piece >= next {
                let share = (next - walked) / piece
                out.append(CGPoint(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share))
                next += step
            }
            walked += piece
        }
        while out.count < count - 1 { out.append(last) }  // rounding left one short
        out.append(last)
        return out
    }

    // MARK: Small sums

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    private static func length(_ line: [CGPoint]) -> CGFloat {
        zip(line, line.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func mirror(_ point: CGPoint, in centre: CGPoint) -> CGPoint {
        CGPoint(x: 2 * centre.x - point.x, y: 2 * centre.y - point.y)
    }

    /// The waypoints without repeats: two in one place give the curve no direction.
    private static func distinct(_ points: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for point in points where point.x.isFinite && point.y.isFinite {
            if let last = out.last, distance(last, point) < 0.01 { continue }
            out.append(point)
        }
        return out
    }

    private static func isCorner(_ before: CGPoint, _ at: CGPoint, _ after: CGPoint) -> Bool {
        let (ax, ay) = (at.x - before.x, at.y - before.y)
        let (bx, by) = (after.x - at.x, after.y - at.y)
        let size = hypot(ax, ay) * hypot(bx, by)
        guard size > 0 else { return false }
        return (ax * bx + ay * by) / size < cos(cornerDegrees * .pi / 180)
    }
}
