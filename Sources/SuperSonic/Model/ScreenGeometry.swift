// Where things go on a Mac with several displays. Two coordinate systems
// meet here:
//   - the contracts (and Accessibility) measure from the TOP left of the
//     primary display, y growing downward;
//   - AppKit windows measure from the BOTTOM left of the primary display,
//     y growing upward.
// Displays left of or above the primary one have negative coordinates in
// one system or the other. All of it is plain arithmetic on rectangles, so
// it is tested with made-up display layouts.
import CoreGraphics
import Foundation

struct ScreenLayout: Equatable, Sendable {
    /// Each display's frame as AppKit gives it. The primary display (the one
    /// whose origin is 0,0) comes first, as in `NSScreen.screens`.
    let frames: [CGRect]

    init(frames: [CGRect]) { self.frames = frames }

    /// The height that flips y between the two systems.
    var primaryHeight: CGFloat { frames.first?.height ?? 0 }

    /// Contract coordinates to AppKit coordinates. The same formula works on
    /// every display, because both systems share the primary display's left
    /// edge and differ only in where y starts and which way it grows.
    func appKit(fromTopLeft rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    func topLeft(fromAppKit rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The display under a point (AppKit coordinates). A point in the gap
    /// between displays gets the nearest one, so there is always an answer.
    func display(containing point: CGPoint) -> Int? {
        if let inside = frames.firstIndex(where: { $0.contains(point) }) { return inside }
        return frames.indices.min { distance(point, frames[$0]) < distance(point, frames[$1]) }
    }

    /// The display that shows most of a rectangle (AppKit coordinates), or nil when none shows any of it.
    func display(showing rect: CGRect) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (index, frame) in frames.enumerated() {
            let overlap = frame.intersection(rect)
            guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (index, area) }
        }
        return best?.index
    }

    private func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

/// Where the highlight window goes for a target the agent is acting on.
struct HighlightPlacement: Equatable, Sendable {
    /// The click-through window, in AppKit coordinates.
    let window: CGRect
    /// The outline inside that window, measured from the window's top left (what SwiftUI draws in).
    let outline: CGRect
    /// Index of the display it is on.
    let display: Int

    /// Room around the outline for the shock rings.
    static let margin: CGFloat = 44
    /// Space between the thing and the outline, so the outline does not sit on its edge.
    static let breathing: CGFloat = 4
    /// A tiny target (a 10-point checkbox) still gets an outline big enough to see from the back of a room.
    static let minimumSide: CGFloat = 28

    /// `target` is in contract coordinates (top-left origin). Nil when it is
    /// not a real rectangle or is on no display.
    init?(target: CGRect, layout: ScreenLayout) {
        guard !target.isNull, !target.isInfinite, target.width > 0, target.height > 0,
            target.minX.isFinite, target.minY.isFinite, target.width.isFinite, target.height.isFinite
        else { return nil }
        var rect = layout.appKit(fromTopLeft: target).insetBy(dx: -Self.breathing, dy: -Self.breathing)
        if rect.width < Self.minimumSide { rect = rect.insetBy(dx: (rect.width - Self.minimumSide) / 2, dy: 0) }
        if rect.height < Self.minimumSide { rect = rect.insetBy(dx: 0, dy: (rect.height - Self.minimumSide) / 2) }
        guard let index = layout.display(showing: rect) else { return nil }
        // A target that runs off its display (a half-hidden window) is outlined where it can be seen.
        let visible = rect.intersection(layout.frames[index])
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        window = visible.insetBy(dx: -Self.margin, dy: -Self.margin)
        outline = CGRect(x: Self.margin, y: Self.margin, width: visible.width, height: visible.height)
        display = index
    }
}

// MARK: - The display's own place

enum HUDAnchor: String, CaseIterable, Sendable {
    case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight
    /// Wherever the user dragged it.
    case custom

    var name: String {
        switch self {
        case .topLeft: return "Top left"
        case .topCenter: return "Top centre"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomCenter: return "Bottom centre"
        case .bottomRight: return "Bottom right"
        case .custom: return "Where you dragged it"
        }
    }

    /// Where the anchor sits in the free space of a screen: 0...1 from the left and from the bottom.
    var unit: CGPoint? {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 1)
        case .topCenter: return CGPoint(x: 0.5, y: 1)
        case .topRight: return CGPoint(x: 1, y: 1)
        case .bottomLeft: return CGPoint(x: 0, y: 0)
        case .bottomCenter: return CGPoint(x: 0.5, y: 0)
        case .bottomRight: return CGPoint(x: 1, y: 0)
        case .custom: return nil
        }
    }
}

/// Sizes of the display's parts, in one place so the window, the view and the placement agree.
enum HUDMetrics {
    /// The pill: phase, waveform, nose.
    static let pill = CGSize(width: 408, height: 68)
    /// The tallest the caption sheet gets.
    static let captions: CGFloat = 112
    static let gap: CGFloat = 6
    /// Clear space around the drawing inside the window, for the shadow and glow.
    static let pad: CGFloat = 22
    static var window: CGSize {
        CGSize(width: pill.width + pad * 2, height: pill.height + gap + captions + pad * 2)
    }
}

/// The remembered place of the display: a spot relative to a screen, not a
/// point on one particular screen, so it can open on whichever screen the
/// pointer is on and still be "where I left it".
struct HUDPlacement: Equatable, Sendable {
    var anchor: HUDAnchor
    /// For `.custom`: the pill's place in the free space of the screen, 0...1 from the left and from the bottom.
    var unit: CGPoint

    /// Distance kept from the screen's edges for the presets.
    static let margin: CGFloat = 14

    static let standard = HUDPlacement(anchor: .topCenter, unit: CGPoint(x: 0.5, y: 1))

    init(anchor: HUDAnchor, unit: CGPoint = CGPoint(x: 0.5, y: 1)) {
        self.anchor = anchor
        self.unit = anchor.unit ?? CGPoint(x: min(1, max(0, unit.x)), y: min(1, max(0, unit.y)))
    }

    /// Captions open below the pill in the upper half of a screen and above
    /// it in the lower half, so they never run off the edge.
    var captionsBelow: Bool { unit.y >= 0.5 }

    /// The pill's frame on a screen whose usable area (AppKit coordinates, without menu bar and Dock) is `visible`.
    func pillFrame(visible: CGRect, pill: CGSize = HUDMetrics.pill) -> CGRect {
        let inset = anchor == .custom ? 0 : Self.margin
        let area = visible.insetBy(dx: inset, dy: inset)
        let freeX = max(0, area.width - pill.width)
        let freeY = max(0, area.height - pill.height)
        return CGRect(x: area.minX + freeX * unit.x, y: area.minY + freeY * unit.y, width: pill.width, height: pill.height)
    }

    /// The window that holds a pill at `pill`: the caption space hangs below or stands above it.
    static func windowFrame(pill: CGRect, captionsBelow: Bool) -> CGRect {
        let size = HUDMetrics.window
        let x = pill.minX - HUDMetrics.pad
        let y = captionsBelow ? pill.maxY + HUDMetrics.pad - size.height : pill.minY - HUDMetrics.pad
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The other way round: where the pill is inside a window at `window`.
    static func pillFrame(window: CGRect, captionsBelow: Bool, pill: CGSize = HUDMetrics.pill) -> CGRect {
        let y = captionsBelow ? window.maxY - HUDMetrics.pad - pill.height : window.minY + HUDMetrics.pad
        return CGRect(x: window.minX + HUDMetrics.pad, y: y, width: pill.width, height: pill.height)
    }

    /// After a drag: remember where the pill ended up, relative to its screen.
    static func custom(pill: CGRect, visible: CGRect) -> HUDPlacement {
        let freeX = visible.width - pill.width
        let freeY = visible.height - pill.height
        let x = freeX > 0 ? (pill.minX - visible.minX) / freeX : 0.5
        let y = freeY > 0 ? (pill.minY - visible.minY) / freeY : 1
        return HUDPlacement(anchor: .custom, unit: CGPoint(x: x, y: y))
    }
}
