// A drawing as mouse input: for each stroke the pointer goes to its start,
// the left button goes down, the pointer is dragged along the stroke in
// small even steps, and the button comes up. Pure, like the other plans:
// tests read the events and nothing touches the Mac.
import CoreGraphics
import Foundation
import SuperSonicTypes

enum DrawPlan {
    /// How far the pointer moves between two points of a drag, in screen points.
    static let spacing: CGFloat = 3
    /// The wait after each point of a drag, in milliseconds. A drawing app
    /// reads the mouse as it comes: faster than this and it joins far-apart
    /// points with straight lines. (5 ms between points and 40 ms between
    /// strokes is what another drawing project found to work; not measured here.)
    static let pointWait = 5
    /// The wait between one stroke's release and the next stroke.
    static let strokeWait = 40
    /// The most points one drawing is dragged through, dots and stroke ends aside:
    /// at `pointWait` each that is 40 seconds. A longer drawing gets longer steps, not more time.
    static let mostPoints = 8000
    /// More strokes or waypoints than this is not a drawing a person asked for.
    static let mostStrokes = 400
    static let mostWaypoints = 50_000

    /// The points the pointer is dragged through for each stroke, in order.
    /// Empty strokes are left out. A stroke with one place in it is a dot: a
    /// drag of one point and back, because many apps draw nothing for a click.
    /// Throws if any point, given or worked out, is on no display.
    static func paths(for strokes: [[CGPoint]], onScreen: (CGPoint) -> Bool) throws -> [[CGPoint]] {
        let strokes = strokes.filter { !$0.isEmpty }
        guard strokes.count <= mostStrokes, strokes.reduce(0, { $0 + $1.count }) <= mostWaypoints else {
            throw MacControlError.drawingTooBig
        }
        guard strokes.allSatisfy({ $0.allSatisfy(onScreen) }) else { throw MacControlError.drawingOffScreen }

        var paths = strokes.map { StrokeSmoothing.samples(through: $0, spacing: spacing, limit: mostPoints) }
        let count = paths.reduce(0) { $0 + $1.count }
        if count > mostPoints {
            // Too long to draw at this step: each stroke gets its share of the points.
            paths = zip(strokes, paths).map { stroke, path in
                StrokeSmoothing.samples(through: stroke, spacing: spacing, limit: max(2, path.count * mostPoints / count))
            }
        }
        paths = paths.map { path in
            guard path.count == 1 else { return path }
            let at = path[0]
            let nearby = [CGPoint(x: at.x + 1, y: at.y), CGPoint(x: at.x - 1, y: at.y), CGPoint(x: at.x, y: at.y + 1), CGPoint(x: at.x, y: at.y - 1)]
            return [at, nearby.first(where: onScreen) ?? at, at]
        }
        // The curve between two points on screen can cross a gap between displays.
        guard paths.allSatisfy({ $0.allSatisfy(onScreen) }) else { throw MacControlError.drawingOffScreen }
        return paths
    }

    /// The mouse events that draw `paths`: down at each path's first point,
    /// dragged through the rest, up at its last.
    static func events(for paths: [[CGPoint]]) -> [InputEvent] {
        var out: [InputEvent] = []
        for path in paths {
            guard let first = path.first, let last = path.last else { continue }
            if !out.isEmpty { out.append(.pause(milliseconds: strokeWait)) }
            // Go there first and let the app notice the pointer, as for a click.
            out += [.mouseMove(first), .pause(milliseconds: 20), .mouseDown(first, .left, click: 1), .pause(milliseconds: 15)]
            for point in path.dropFirst() { out += [.mouseDrag(point, .left), .pause(milliseconds: pointWait)] }
            out.append(.mouseUp(last, .left, click: 1))
        }
        return out
    }
}

extension MacControlError {
    static let drawingOffScreen = MacControlError("Part of the drawing is off the screen")
    static let drawingTooBig = MacControlError("That drawing has too many strokes to draw")
}
