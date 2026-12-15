// Decides what a stream of keyboard and mouse events means: Esc twice, the
// user taking over, or nothing. Pure, so tests feed it events by hand.
// It is told only whether a key was Esc, never which key it was.
import CoreGraphics
import Foundation

struct ObservedInput: Equatable {
    enum Kind: Equatable {
        case keyDown, mouseDown, mouseMove, scroll
    }

    var kind: Kind
    var time: TimeInterval
    /// Posted by SuperSonic itself (it carries our tag).
    var own = false
    var isEscape = false
    /// A key held down repeats; that is one press, not many.
    var isRepeat = false
    /// How far the pointer moved, in points.
    var distance: CGFloat = 0
}

struct InputArbiter {
    enum Signal: Equatable {
        case escapeTwice
        case activity(InputWatcher.Activity)
    }

    /// Two Esc presses this close together count as a double press.
    var escapeWindow: TimeInterval = 1.0
    /// The pointer must travel this far within `moveWindow` to count as the user moving it:
    /// a bumped desk should not pause the agent.
    var moveDistance: CGFloat = 12
    var moveWindow: TimeInterval = 0.5
    /// The same kind of activity is reported at most this often.
    var repeatInterval: TimeInterval = 0.2

    private var lastEscape: TimeInterval?
    private var moveStart: TimeInterval = 0
    private var moved: CGFloat = 0
    private var lastReported: [InputWatcher.Activity: TimeInterval] = [:]

    mutating func observe(_ input: ObservedInput) -> [Signal] {
        // Our own clicks and keystrokes are not the user.
        if input.own { return [] }
        switch input.kind {
        case .keyDown:
            if input.isRepeat { return [] }
            var out = report(.keyboard, at: input.time)
            if input.isEscape {
                if let last = lastEscape, input.time - last <= escapeWindow {
                    lastEscape = nil
                    out.insert(.escapeTwice, at: 0)
                } else {
                    lastEscape = input.time
                }
            } else {
                // Esc, something else, Esc is not a double press.
                lastEscape = nil
            }
            return out
        case .mouseDown:
            return report(.mouse, at: input.time)
        case .scroll:
            return report(.scroll, at: input.time)
        case .mouseMove:
            if input.time - moveStart > moveWindow {
                moveStart = input.time
                moved = 0
            }
            moved += input.distance
            guard moved >= moveDistance else { return [] }
            moved = 0
            moveStart = input.time
            return report(.mouse, at: input.time)
        }
    }

    private mutating func report(_ activity: InputWatcher.Activity, at time: TimeInterval) -> [Signal] {
        if let last = lastReported[activity], time - last < repeatInterval { return [] }
        lastReported[activity] = time
        return [.activity(activity)]
    }
}
