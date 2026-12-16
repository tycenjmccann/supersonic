// SVG path data as pen strokes. A model draws best in SVG, and a mouse can
// only follow points, so every command of a path (M L H V C S Q T A Z, in
// capitals or small letters) is turned into the points along it. One stroke
// per subpath: the pen lifts wherever the path moves without drawing.
//
// Path data from a model can be cut short or plain wrong. Reading stops at
// the first thing that is not path data and keeps what came before it.
import CoreGraphics
import Foundation

enum SVGPath {
    /// The most points one curve or arc is cut into.
    static let mostPointsPerCurve = 96
    /// The most points one path gives. A path longer than this is not a simple drawing.
    static let mostPoints = 6000

    /// The strokes of path data `d`. Curves are cut into points no more than
    /// about `step` apart (in the path's own units); straight lines keep their two ends.
    static func strokes(_ d: String, step: CGFloat = 2) -> [[CGPoint]] {
        var reader = Reader(Array(d.utf8))
        var out: [[CGPoint]] = []
        var current: [CGPoint] = []
        var pen = CGPoint.zero
        var start = CGPoint.zero
        var command: UInt8 = 0
        // The last control point of the curve before, for S and T to mirror.
        var cubicControl: CGPoint?
        var quadControl: CGPoint?
        var count = 0
        var moved = false
        let step = step.isFinite && step > 0 ? step : 2

        func flush() {
            if current.count > 1 { out.append(current) }
            current = []
        }
        func add(_ point: CGPoint) {
            if current.isEmpty { current = [pen] }
            if current.last != point {
                current.append(point)
                count += 1
            }
            pen = point
        }
        func place(_ point: CGPoint, relative: Bool) -> CGPoint {
            relative ? CGPoint(x: pen.x + point.x, y: pen.y + point.y) : point
        }

        reading: while count < mostPoints {
            reader.skipSeparators()
            if reader.atEnd { break }
            let began = reader.at
            if let letter = reader.letter() {
                command = letter
            } else {
                // A number where a command could stand repeats the last command; after a move, as lines.
                switch command {
                case UInt8(ascii: "M"): command = UInt8(ascii: "L")
                case UInt8(ascii: "m"): command = UInt8(ascii: "l")
                default: break
                }
            }
            let relative = command >= UInt8(ascii: "a")
            let kind = Character(UnicodeScalar(relative ? command - 32 : command))
            // Before the first move there is nowhere to draw from.
            if !moved, kind != "M" { break }
            var mirrorCubic: CGPoint?
            var mirrorQuad: CGPoint?
            switch kind {
            case "M":
                guard let p = reader.point() else { break reading }
                flush()
                moved = true
                pen = place(p, relative: relative)
                start = pen
                current = [pen]
            case "L":
                guard let p = reader.point() else { break reading }
                add(place(p, relative: relative))
            case "H":
                guard let x = reader.number() else { break reading }
                add(CGPoint(x: relative ? pen.x + x : x, y: pen.y))
            case "V":
                guard let y = reader.number() else { break reading }
                add(CGPoint(x: pen.x, y: relative ? pen.y + y : y))
            case "C", "S":
                var c1 = cubicControl.map { CGPoint(x: 2 * pen.x - $0.x, y: 2 * pen.y - $0.y) } ?? pen
                if kind == "C" {
                    guard let p = reader.point() else { break reading }
                    c1 = place(p, relative: relative)
                }
                guard let second = reader.point(), let last = reader.point() else { break reading }
                let c2 = place(second, relative: relative)
                let end = place(last, relative: relative)
                let from = pen
                let length = distance(from, c1) + distance(c1, c2) + distance(c2, end)
                for t in fractions(length: length, step: step) {
                    let u = 1 - t
                    add(CGPoint(
                        x: u * u * u * from.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * end.x,
                        y: u * u * u * from.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * end.y))
                }
                add(end)
                mirrorCubic = c2
            case "Q", "T":
                var control = quadControl.map { CGPoint(x: 2 * pen.x - $0.x, y: 2 * pen.y - $0.y) } ?? pen
                if kind == "Q" {
                    guard let p = reader.point() else { break reading }
                    control = place(p, relative: relative)
                }
                guard let last = reader.point() else { break reading }
                let end = place(last, relative: relative)
                let from = pen
                for t in fractions(length: distance(from, control) + distance(control, end), step: step) {
                    let u = 1 - t
                    add(CGPoint(
                        x: u * u * from.x + 2 * u * t * control.x + t * t * end.x,
                        y: u * u * from.y + 2 * u * t * control.y + t * t * end.y))
                }
                add(end)
                mirrorQuad = control
            case "A":
                guard let rx = reader.number(), let ry = reader.number(), let turn = reader.number(), let large = reader.flag(),
                    let sweep = reader.flag(), let last = reader.point()
                else { break reading }
                let end = place(last, relative: relative)
                for point in arc(from: pen, to: end, rx: rx, ry: ry, degrees: turn, large: large, sweep: sweep, step: step) { add(point) }
                add(end)
            case "Z":
                if current.count > 1 { add(start) }  // which also puts the pen back there
                flush()
            default:
                break reading  // not a path command
            }
            cubicControl = mirrorCubic
            quadControl = mirrorQuad
            // Every turn must read something. Z reads no numbers, so numbers after
            // it would be taken as Z again and again, for ever: they end the path.
            if reader.at == began { break }
        }
        flush()
        return out
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    /// Where to cut a curve of about this length: the fractions between its ends.
    private static func fractions(length: CGFloat, step: CGFloat) -> [CGFloat] {
        // Numbers too large to add up give a length that is no number: such a curve gets no points of its own.
        guard length.isFinite else { return [] }
        // Capped before it is made a whole number: a length in the billions of billions is none.
        // Never fewer than four pieces: a short curve should still look like one.
        let wanted = (length / step).rounded(.up)
        let pieces = wanted >= CGFloat(mostPointsPerCurve) ? mostPointsPerCurve : max(4, Int(wanted))
        return (1..<pieces).map { CGFloat($0) / CGFloat(pieces) }
    }

    /// The points along an elliptical arc, its two ends left out. The
    /// arithmetic is the SVG specification's (implementation notes, "conversion
    /// from endpoint to center parameterization").
    private static func arc(
        from: CGPoint, to: CGPoint, rx: CGFloat, ry: CGFloat, degrees: CGFloat, large: Bool, sweep: Bool, step: CGFloat
    ) -> [CGPoint] {
        var (rx, ry) = (abs(rx), abs(ry))
        guard from != to, rx > 0, ry > 0, rx.isFinite, ry.isFinite, degrees.isFinite else { return [] }  // a straight line
        let turn = degrees * .pi / 180
        let (cosTurn, sinTurn) = (cos(turn), sin(turn))
        let (halfX, halfY) = ((from.x - to.x) / 2, (from.y - to.y) / 2)
        let x1 = cosTurn * halfX + sinTurn * halfY
        let y1 = -sinTurn * halfX + cosTurn * halfY
        // Radii too small to reach are grown until they just do.
        let reach = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if reach > 1 {
            rx *= reach.squareRoot()
            ry *= reach.squareRoot()
        }
        let above = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let below = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let factor = (large != sweep ? 1 : -1) * max(0, above / below).squareRoot()
        let (cx1, cy1) = (factor * rx * y1 / ry, -factor * ry * x1 / rx)
        let centre = CGPoint(x: cosTurn * cx1 - sinTurn * cy1 + (from.x + to.x) / 2, y: sinTurn * cx1 + cosTurn * cy1 + (from.y + to.y) / 2)
        let begin = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var sweepAngle = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - begin
        if sweep, sweepAngle < 0 { sweepAngle += 2 * .pi }
        if !sweep, sweepAngle > 0 { sweepAngle -= 2 * .pi }
        // Radii too large or too small to do sums with leave a sweep that is no number: `fractions` then gives no points.
        return fractions(length: abs(sweepAngle) * max(rx, ry), step: step).map { t in
            let angle = begin + sweepAngle * t
            let (x, y) = (rx * cos(angle), ry * sin(angle))
            return CGPoint(x: centre.x + cosTurn * x - sinTurn * y, y: centre.y + sinTurn * x + cosTurn * y)
        }
    }

    /// Walks the bytes of path data: letters, numbers and the commas and spaces between.
    struct Reader {
        let bytes: [UInt8]
        var at = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool { at >= bytes.count }

        mutating func skipSeparators() {
            while at < bytes.count, bytes[at] == UInt8(ascii: ",") || bytes[at] <= 32 { at += 1 }
        }

        /// The command letter here, if there is one.
        mutating func letter() -> UInt8? {
            guard at < bytes.count else { return nil }
            let byte = bytes[at]
            guard (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) else { return nil }
            at += 1
            return byte
        }

        /// The number here. Numbers may run together ("10-5", ".5.5"), so it ends where the next one starts.
        mutating func number() -> CGFloat? {
            skipSeparators()
            var end = at
            func digit(_ index: Int) -> Bool { index < bytes.count && bytes[index] >= 48 && bytes[index] <= 57 }
            if end < bytes.count, bytes[end] == UInt8(ascii: "-") || bytes[end] == UInt8(ascii: "+") { end += 1 }
            var digits = 0
            while digit(end) {
                end += 1
                digits += 1
            }
            if end < bytes.count, bytes[end] == UInt8(ascii: ".") {
                end += 1
                while digit(end) {
                    end += 1
                    digits += 1
                }
            }
            guard digits > 0 else { return nil }
            if end < bytes.count, bytes[end] == UInt8(ascii: "e") || bytes[end] == UInt8(ascii: "E") {
                var power = end + 1
                if power < bytes.count, bytes[power] == UInt8(ascii: "-") || bytes[power] == UInt8(ascii: "+") { power += 1 }
                if digit(power) {
                    while digit(power) { power += 1 }
                    end = power
                }
            }
            guard let value = Double(String(decoding: bytes[at..<end], as: UTF8.self)), value.isFinite else { return nil }
            at = end
            return CGFloat(value)
        }

        mutating func point() -> CGPoint? {
            guard let x = number(), let y = number() else { return nil }
            return CGPoint(x: x, y: y)
        }

        /// One digit, 0 or 1: an arc's flags may be written with nothing between them.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard at < bytes.count, bytes[at] == UInt8(ascii: "0") || bytes[at] == UInt8(ascii: "1") else { return nil }
            at += 1
            return bytes[at - 1] == UInt8(ascii: "1")
        }
    }
}
