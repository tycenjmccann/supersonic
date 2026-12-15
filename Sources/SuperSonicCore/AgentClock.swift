// Time as the agent reads it. Every "how long ago" and every pause the agent
// makes on purpose (waiting for the user's hands to go still, for the screen
// to settle, for an app to come to the front) goes through this, so a test
// owns the clock and no test depends on how fast the machine is. The app
// uses the system's.
//
// Two things stay on real time, because they race real work: the limit on a
// vision call and the limit on a whole tool. Their tests hold the work back
// instead of timing it.
import Foundation

public struct AgentClock: Sendable {
    /// Seconds on a clock that only goes forward.
    public var now: @Sendable () -> Double
    /// Pause for this many seconds. Returns early if the task is cancelled.
    public var sleep: @Sendable (Double) async -> Void

    public init(now: @escaping @Sendable () -> Double, sleep: @escaping @Sendable (Double) async -> Void) {
        self.now = now
        self.sleep = sleep
    }

    /// The Mac's own clock.
    public static let system = AgentClock(
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { seconds in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
        })

    /// Pause for a `Duration`, as the options are written.
    func sleep(for duration: Duration) async {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
        if seconds > 0 { await sleep(seconds) }
    }
}

extension Duration {
    /// As seconds, for sums with the clock.
    var asSeconds: Double { Double(components.seconds) + Double(components.attoseconds) * 1e-18 }
}
