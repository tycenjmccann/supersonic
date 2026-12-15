// How long the highlight stays. The agent clears `target` the moment a tool
// ends, and a press takes a tenth of a second: far too short for a person
// to see what was pressed. So the highlight stays a little after the target
// is cleared, unless a new target takes its place (it moves there at once)
// or the session stops (it goes at once: nothing stale stays on screen).
import CoreGraphics
import Foundation

struct HighlightLinger: Equatable {
    /// How long the highlight stays after the agent has cleared its target.
    static let seconds: TimeInterval = 0.9

    private var shown: CGRect?
    /// When the agent cleared the target that is still being shown, or nil while the target is live.
    private var clearedAt: TimeInterval?

    /// The latest word from the agent. `target` nil means "no target now"; `running` false means the session is off or failed.
    mutating func update(target: CGRect?, running: Bool, now: TimeInterval) {
        guard running else {
            shown = nil
            clearedAt = nil
            return
        }
        if let target {
            shown = target
            clearedAt = nil
        } else if shown != nil, clearedAt == nil {
            clearedAt = now
        }
    }

    /// What to highlight at `now`, or nil for nothing.
    func visible(at now: TimeInterval) -> CGRect? {
        if let clearedAt, now - clearedAt >= Self.seconds { return nil }
        return shown
    }

    /// When to look again because the lingering highlight is due to go, or nil when nothing is pending.
    var expires: TimeInterval? { clearedAt.map { $0 + Self.seconds } }
}
