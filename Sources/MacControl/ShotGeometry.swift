// The arithmetic between a picture's pixels and the screen's points, and the
// choice of which display a window is on. Pure: tests check it with numbers.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// One display: its place among the others in screen points (origin at the top
/// left of the main display, so displays to the left or above have negative
/// coordinates) and how many pixels it has per point.
struct DisplayInfo: Equatable {
    let id: UInt32
    let frame: CGRect
    let scale: CGFloat
}

enum ShotGeometry {
    /// The longest edge a picture may have, in pixels.
    static let longestEdge = 1280

    /// The display that shows most of `rect`, else the first (the main one).
    static func display(for rect: CGRect, among displays: [DisplayInfo]) -> DisplayInfo? {
        var best: (display: DisplayInfo, area: CGFloat)?
        for d in displays {
            let shown = d.frame.intersection(rect)
            let area = shown.isNull ? 0 : shown.width * shown.height
            if area > (best?.area ?? 0) { best = (d, area) }
        }
        return best?.display ?? displays.first
    }

    /// The part of `rect` on `display`, on whole points so the mapping back is exact.
    /// Nil when none of it is there.
    static func crop(_ rect: CGRect, to display: DisplayInfo) -> CGRect? {
        let shown = rect.intersection(display.frame)
        if shown.isNull { return nil }
        let x0 = shown.minX.rounded(.down), y0 = shown.minY.rounded(.down)
        let x1 = shown.maxX.rounded(.up), y1 = shown.maxY.rounded(.up)
        let whole = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(display.frame)
        return whole.width >= 1 && whole.height >= 1 ? whole : nil
    }

    /// Pixel size for a picture of `points` at `scale` pixels per point: native size,
    /// shrunk to fit `longestEdge`, never enlarged.
    static func pixelSize(points: CGSize, scale: CGFloat, longestEdge: Int = ShotGeometry.longestEdge) -> (width: Int, height: Int) {
        let w = points.width * scale, h = points.height * scale
        let shrink = min(1, CGFloat(longestEdge) / max(w, h, 1))
        return (max(1, Int((w * shrink).rounded())), max(1, Int((h * shrink).rounded())))
    }
}

public extension Screenshot {
    /// The screen point that a pixel of the picture shows (pixel origin at the top left).
    func screenPoint(forPixel pixel: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + pixel.x * frame.width / max(pixelSize.width, 1),
                y: frame.minY + pixel.y * frame.height / max(pixelSize.height, 1))
    }

    /// The pixel of the picture that shows a screen point, or nil when the point is outside it.
    func pixel(forScreenPoint point: CGPoint) -> CGPoint? {
        guard frame.contains(point), frame.width > 0, frame.height > 0 else { return nil }
        return CGPoint(x: (point.x - frame.minX) * pixelSize.width / frame.width,
                       y: (point.y - frame.minY) * pixelSize.height / frame.height)
    }
}
