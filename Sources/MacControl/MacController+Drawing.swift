// Drawing with the mouse in whatever canvas is in front.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension MacController: MacDrawing {
    /// Drags the pointer along each stroke with the left button down. The
    /// waypoints are smoothed into small even steps first, and every step is
    /// checked to be on a display before anything is posted.
    ///
    /// If it stops part-way (the task is cancelled, as Esc twice does, or the
    /// Mac refuses an event) the button is let go where the pointer is: a
    /// button left down would drag whatever the user touches next.
    public func draw(_ strokes: [[CGPoint]]) async throws {
        if strokes.allSatisfy(\.isEmpty) { return }
        try await run { cancel in
            let frames = self.displays().map(\.frame)
            let paths = try DrawPlan.paths(for: strokes) { point in frames.contains { $0.contains(point) } }
            try self.post(DrawPlan.events(for: paths), cancel: cancel)
        }
    }
}
