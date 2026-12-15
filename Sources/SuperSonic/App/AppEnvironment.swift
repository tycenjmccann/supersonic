// Everything the app needs from outside its own module, as one value. The
// composition root fills it with the real parts; the smoke run and the
// tests fill it with stand-ins. The rest of the app never names a type
// from another module.
import Foundation
import SuperSonicTypes

/// What one session's parts may tell the app outside the `AgentRunning` contract. Both may be called from any thread.
struct SessionReports: Sendable {
    /// Something broke that the contract has no way to report (the microphone going away under a running
    /// session): one plain sentence. The session is stopped and the sentence shown.
    var fail: @Sendable (String) -> Void
    /// Something worth a line on the display for a few seconds, without stopping anything.
    var note: @Sendable (String) -> Void
    /// Where everything the agent does goes when a session log is kept. Nil when none is: then nothing is collected.
    var trace: (@Sendable (TraceLine) -> Void)?
    /// Where the maker leaves a way to ask the agent for its own summary of the session (per-turn timings, tokens).
    var summary = SessionSummary()
}

/// Holds the agent's "sum the session up" for whoever closes the log.
final class SessionSummary: @unchecked Sendable {
    private let lock = NSLock()
    private var ask: (@Sendable () -> String)?

    func provide(_ ask: @escaping @Sendable () -> String) { lock.withLock { self.ask = ask } }

    /// The summary as text, or nothing when the agent offers none.
    var text: String { lock.withLock { ask }?() ?? "" }
}

/// Builds one session's agent.
typealias AgentMaker = @MainActor (SessionConfig, SessionReports) -> AgentRunning

@MainActor
struct AppEnvironment {
    /// Where settings are kept.
    var store: KeyValueStore
    var permissions: PermissionsProviding
    var signIn: AWSSignInChecking
    var escape: EscapeWatching
    /// Builds the parts of one session. Called on every Start, so a change in Settings takes effect on the next one.
    var makeAgent: AgentMaker
    /// True while the agent is the scripted stand-in. The display says so, so a rehearsal is never mistaken for the real thing.
    var standIn: Bool
    /// False in the smoke run: no window that could take the keyboard is opened by itself.
    var opensOnboarding = true
    /// For the real smoke run only: a way to look beneath the contract (is sound still playing, which tools ran).
    var probe: SessionProbe?
    /// False in every smoke run: the global shortcuts belong to the app the user is running, and a second
    /// process registering the same ones could take them from it.
    var registersHotkeys = true
    /// False for a smoke run asked to stay out of sight (--hidden): no menu-bar item, and the display and the
    /// highlight are never put on screen. Everything else runs as usual.
    var showsInterface = true
    /// Where session logs go.
    var logFolder = SessionLog.standardFolder
}
