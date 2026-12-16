// From a model's reply to strokes a mouse can follow: find the SVG in
// whatever words surround it, turn its shapes into points, and fit them
// inside the canvas. Pure, so tests feed it the replies models really send.
import CoreGraphics
import Foundation

enum Sketch {
    /// The longer side of the box the model draws in. Small whole numbers: fewer tokens, a quicker answer.
    static let boxSide: CGFloat = 300
    /// Kept clear inside the canvas on every side, as a share of its shorter side.
    static let margin: CGFloat = 0.06
    /// A canvas with a side shorter than this, in points, is not drawn in.
    static let smallestCanvas: CGFloat = 80
    /// Nor is one with a side longer than this: no desk of displays is that large.
    static let largestCanvas: CGFloat = 100_000
    /// The most strokes a drawing keeps. The first ones are the big shapes; what is cut is detail.
    static let mostStrokes = 60
    /// The longest a drawing may be, all strokes together, in canvas widths plus heights.
    static let mostLength: CGFloat = 8
    /// Points of a stroke are never further apart than this, in screen points, so
    /// a straight side stays straight and a corner stays a corner when the line is smoothed.
    static let gap: CGFloat = 6
    /// A coordinate further from zero than this is not part of any drawing.
    static let farthest: CGFloat = 1e9

    /// The box to ask the model to draw in: the shape of the canvas, its longer side `boxSide`.
    static func box(for canvas: CGSize) -> CGSize {
        guard canvas.width.isFinite, canvas.height.isFinite, canvas.width > 0, canvas.height > 0 else {
            return CGSize(width: boxSide, height: boxSide)
        }
        let scale = boxSide / max(canvas.width, canvas.height)
        return CGSize(width: max(20, (canvas.width * scale).rounded()), height: max(20, (canvas.height * scale).rounded()))
    }

    // MARK: Reading the reply

    private static let shape = try! NSRegularExpression(
        pattern: #"<\s*(path|line|polyline|polygon|rect|circle|ellipse)\b([^<>]*)>"#, options: [.caseInsensitive])
    private static let attribute = try! NSRegularExpression(pattern: #"([A-Za-z][-A-Za-z0-9:]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)

    /// The strokes of the SVG in `reply`, in the order it lists them, in the
    /// box's own coordinates. Words around the SVG, a code fence, a missing
    /// `<svg>` tag and a last shape cut off mid-way are all fine. Numbers far
    /// outside the box are pulled back to within one box of it.
    static func strokes(in reply: String, box: CGSize) throws -> [[CGPoint]] {
        let step = max(box.width, box.height) / 150
        var out: [[CGPoint]] = []
        let whole = NSRange(reply.startIndex..., in: reply)
        for match in shape.matches(in: reply, range: whole) {
            guard let nameRange = Range(match.range(at: 1), in: reply), let restRange = Range(match.range(at: 2), in: reply) else { continue }
            let fields = attributes(String(reply[restRange]))
            out += strokes(of: reply[nameRange].lowercased(), fields, step: step)
        }
        let low = CGPoint(x: -box.width, y: -box.height)
        let high = CGPoint(x: 2 * box.width, y: 2 * box.height)
        out = out.map { stroke in stroke.map { CGPoint(x: min(max($0.x, low.x), high.x), y: min(max($0.y, low.y), high.y)) } }
        guard !out.isEmpty else { throw DrawError.noDrawing }
        return out
    }

    private static func attributes(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for match in attribute.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let name = Range(match.range(at: 1), in: text) else { continue }
            let value = Range(match.range(at: 2), in: text) ?? Range(match.range(at: 3), in: text)
            fields[text[name].lowercased()] = value.map { String(text[$0]) } ?? ""
        }
        return fields
    }

    /// The numbers in an attribute such as `points="10,20 30,40"`.
    private static func numbers(_ text: String?) -> [CGFloat] {
        var reader = SVGPath.Reader(Array((text ?? "").utf8))
        var out: [CGFloat] = []
        while out.count < SVGPath.mostPoints, let value = reader.number() { out.append(value) }
        return out
    }

    private static func strokes(of shape: String, _ fields: [String: String], step: CGFloat) -> [[CGPoint]] {
        func value(_ name: String) -> CGFloat { numbers(fields[name]).first ?? 0 }
        switch shape {
        case "path":
            return SVGPath.strokes(fields["d"] ?? "", step: step)
        case "line":
            let (from, to) = (CGPoint(x: value("x1"), y: value("y1")), CGPoint(x: value("x2"), y: value("y2")))
            return from == to ? [] : [[from, to]]
        case "polyline", "polygon":
            let values = numbers(fields["points"])
            var points = stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
            if shape == "polygon", let first = points.first, points.count > 2 { points.append(first) }
            return points.count > 1 ? [points] : []
        case "rect":
            let (x, y, width, height) = (value("x"), value("y"), value("width"), value("height"))
            guard width > 0, height > 0 else { return [] }
            return [[
                CGPoint(x: x, y: y), CGPoint(x: x + width, y: y), CGPoint(x: x + width, y: y + height), CGPoint(x: x, y: y + height),
                CGPoint(x: x, y: y),
            ]]
        case "circle", "ellipse":
            let centre = CGPoint(x: value("cx"), y: value("cy"))
            let rx = shape == "circle" ? value("r") : value("rx")
            let ry = shape == "circle" ? value("r") : value("ry")
            // Two half turns, as path data: the arc arithmetic lives in one place.
            let d = "M\(centre.x - rx) \(centre.y) A\(rx) \(ry) 0 1 1 \(centre.x + rx) \(centre.y) A\(rx) \(ry) 0 1 1 \(centre.x - rx) \(centre.y) Z"
            return SVGPath.strokes(d, step: step)
        default:
            return []
        }
    }

    // MARK: Fitting

    /// Throws when `canvas` is no place to draw: too small, far too large, or not a real rectangle.
    static func check(_ canvas: CGRect) throws {
        guard [canvas.minX, canvas.minY, canvas.width, canvas.height].allSatisfy(\.isFinite),
            min(canvas.width, canvas.height) >= smallestCanvas
        else { throw DrawError.smallCanvas }
        guard max(canvas.width, canvas.height) <= largestCanvas else { throw DrawError.hugeCanvas }
    }

    /// The strokes moved and scaled to sit inside `canvas` with a margin, the
    /// drawing's shape kept (the same scale across and down) and centred.
    /// Every point returned is inside the canvas. Too many strokes, or too
    /// much line to draw, are cut from the end.
    static func fit(_ strokes: [[CGPoint]], into canvas: CGRect) throws -> [[CGPoint]] {
        try check(canvas)
        // A point that is not a number, or so far off that sums with it stop being numbers, is left out.
        let real = strokes.map { $0.filter { abs($0.x) < farthest && abs($0.y) < farthest } }
        let kept = real.filter { $0.count > 1 }.prefix(mostStrokes)
        let all = kept.flatMap { $0 }
        guard let first = all.first else { throw DrawError.noDrawing }
        var (low, high) = (first, first)
        for point in all {
            low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
            high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
        }
        let inset = min(canvas.width, canvas.height) * margin
        let room = canvas.insetBy(dx: inset, dy: inset)
        let (width, height) = (high.x - low.x, high.y - low.y)
        // One scale for both directions: the drawing is never stretched.
        var scale = min(width > 0 ? room.width / width : .infinity, height > 0 ? room.height / height : .infinity)
        if !scale.isFinite { scale = 1 }  // every point in one place
        let origin = CGPoint(x: room.midX - (low.x + width / 2) * scale, y: room.midY - (low.y + height / 2) * scale)

        var out: [[CGPoint]] = []
        var left = mostLength * (canvas.width + canvas.height)
        for stroke in kept {
            var placed: [CGPoint] = []
            for point in stroke {
                let next = CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
                guard let last = placed.last else {
                    placed.append(next)
                    continue
                }
                let length = hypot(next.x - last.x, next.y - last.y)
                if length == 0 { continue }
                if length > left {
                    // The drawing ends here, part-way along this line.
                    let t = left / length
                    placed.append(CGPoint(x: last.x + (next.x - last.x) * t, y: last.y + (next.y - last.y) * t))
                    left = 0
                    break
                }
                left -= length
                placed += between(last, next)
                placed.append(next)
            }
            if placed.count > 1 { out.append(placed) }
            if left <= 0 { break }
        }
        guard !out.isEmpty else { throw DrawError.noDrawing }
        return out
    }

    /// The points to add inside a straight line so that no two neighbours are more than `gap` apart.
    private static func between(_ a: CGPoint, _ b: CGPoint) -> [CGPoint] {
        let pieces = Int((hypot(b.x - a.x, b.y - a.y) / gap).rounded(.up))
        guard pieces > 1 else { return [] }
        return (1..<pieces).map { step in
            let t = CGFloat(step) / CGFloat(pieces)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }
}
