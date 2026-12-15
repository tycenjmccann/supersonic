// "Esc twice": two presses close together mean stop. One press is left
// alone, because Esc on its own belongs to whatever app is in front.
import Foundation

struct DoubleTapDetector {
    /// The longest gap between the two presses, in seconds.
    var window: TimeInterval = 0.6
    private var last: TimeInterval?

    init(window: TimeInterval = 0.6) { self.window = window }

    /// Report one press at time `now` (any steadily rising clock). True on the second press of a pair.
    mutating func tap(at now: TimeInterval) -> Bool {
        if let last, now - last >= 0, now - last <= window {
            // The pair is used up, so a third press starts a new pair instead of firing again.
            self.last = nil
            return true
        }
        last = now
        return false
    }

    /// Another key was pressed in between: the two Esc presses no longer belong together.
    mutating func reset() { last = nil }
}
