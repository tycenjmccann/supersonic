// When the display takes clicks, and when it lets them through.
//
// The display floats above everything, often over a window's toolbar or a
// browser's address bar: exactly where SuperSonic itself may need to click.
// So it lets every click through to what is underneath, except when a
// person has brought the pointer to rest on it. The agent's own clicks
// arrive the instant the pointer does, so they pass through; a person's
// come a moment after, so the buttons and dragging work for them.
import CoreGraphics
import Foundation

enum HUDMouseRule {
    /// How long the pointer must rest on the display before it takes clicks.
    static let dwell: TimeInterval = 0.15

    static func takesClicks(pointerOverCard: Bool, restedFor: TimeInterval, acting: Bool, dragging: Bool) -> Bool {
        // A drag in progress must not be cut off, wherever the pointer has got to.
        if dragging { return true }
        // While SuperSonic is doing something on the Mac, nothing of ours is ever in the way.
        guard pointerOverCard, !acting else { return false }
        return restedFor >= dwell
    }

    /// A rectangle the view measured from the TOP left of its window, as a rectangle on the screen (AppKit coordinates).
    static func onScreen(_ rect: CGRect, window: CGRect) -> CGRect {
        CGRect(x: window.minX + rect.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}
