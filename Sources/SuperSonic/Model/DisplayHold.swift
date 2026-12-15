// Keeps the display steady while the agent works through a string of quick
// steps. Each tool call makes the agent's status go "acting: Clicking 3"
// and, a tenth of a second later, back to plain "thinking" until the next
// call starts a few milliseconds on. Shown as it comes, the display's word
// would flip between ACTING and THINKING six times a second, and "Reading
// the screen" (seven hundredths of a second) would be a flash nobody can
// read.
//
// So a step that has just ended stays on the display a little longer,
// unless something else takes its place: the next step, the voice, the
// user, a failure or the end of the session all show at once.
import Foundation
import SuperSonicTypes

struct DisplayHold {
    /// How long a step that has ended stays on the display while nothing but "thinking" follows it.
    static let seconds: TimeInterval = 0.6

    private var step: AgentStatus?
    private var endedAt: TimeInterval?

    /// The status to show for the status the agent has just sent (or still has, when called again later).
    mutating func shown(for status: AgentStatus, now: TimeInterval) -> AgentStatus {
        let working = status.phase == .thinking || status.phase == .acting
        if working, !status.doing.isEmpty {
            // A step in progress: show it, and remember it.
            step = status
            endedAt = nil
            return status
        }
        guard status.phase == .thinking, let step else {
            // Anything else is news and shows at once.
            self.step = nil
            endedAt = nil
            return status
        }
        // Plain thinking, right after a step.
        let ended = endedAt ?? now
        endedAt = ended
        guard now - ended < Self.seconds else {
            self.step = nil
            endedAt = nil
            return status
        }
        var held = status
        held.phase = step.phase
        held.doing = step.doing
        return held
    }

    /// True while a step is being kept on the display past its end: look again soon.
    var isHolding: Bool { step != nil && endedAt != nil }
}
