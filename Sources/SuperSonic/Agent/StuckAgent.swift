// An agent that cannot be stopped, for one purpose: proving that Quit does
// not depend on the agent letting go (`--smoke --stuck`).
import Foundation
import SuperSonicTypes

/// For the smoke run only: an agent whose `stop()` and `halt()` never come back, to prove Quit does not depend on them.
final class StuckAgent: AgentRunning, @unchecked Sendable {
    private let inner: AgentRunning
    init(_ inner: AgentRunning) { self.inner = inner }

    var onStatus: (@MainActor @Sendable (AgentStatus) -> Void)? {
        get { inner.onStatus }
        set { inner.onStatus = newValue }
    }

    func start() async { await inner.start() }
    func stop() async { try? await Task.sleep(nanoseconds: 60_000_000_000) }
    func halt() { Thread.sleep(forTimeInterval: 60) }
    func setMuted(_ muted: Bool) { inner.setMuted(muted) }
    func send(text: String) async { await inner.send(text: text) }
}
