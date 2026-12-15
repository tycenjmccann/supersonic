import Foundation

/// When to send silence because the microphone is quiet.
///
/// The service ends a turn only after some trailing silence, and ends the
/// stream after 55 s without audio frames; a microphone that is muted or
/// gated sends nothing at all. So silence is sent for it, but only when it
/// really said nothing: not when its audio is merely late. A beat of the
/// keeper counts as quiet only if it ran on time (a stalled process may be
/// sitting on audio it has not handed over yet) and no microphone audio is on
/// its way out (a slow socket). `gap` seconds of such quiet must pass before
/// the first silence.
struct MicGaps {
    static let maxFill = 0.5  // the most silence sent in one frame, in seconds

    let gap: Double
    let lateLimit: Double
    private var heardAt = -1e9
    private var unsureAt = -1e9
    /// The stream has audio (speech or silence) up to here.
    private var coveredTo = 0.0

    init(gap: Double, lateLimit: Double) {
        self.gap = gap
        self.lateLimit = lateLimit
    }

    mutating func start(_ now: Double) { coveredTo = now }

    /// Microphone audio has gone out.
    mutating func heard(_ now: Double) {
        heardAt = now
        coveredTo = now
    }

    /// Seconds of silence to send at this beat.
    mutating func silence(_ now: Double, late: Double, busy: Bool) -> Double {
        if busy || late > lateLimit {
            unsureAt = now
            return 0
        }
        if now - max(heardAt, unsureAt) < gap { return 0 }
        let owed = now - coveredTo
        coveredTo = now
        return max(0, min(owed, MicGaps.maxFill))
    }
}
