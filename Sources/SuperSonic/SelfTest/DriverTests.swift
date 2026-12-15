// Checks of AgentDriver against an agent that records what it is asked and
// can be made slow. They protect the two promises the driver makes: the
// interface never waits for the agent, and "running" means one thing.
import Foundation
import SuperSonicTypes

/// An agent that writes down every call and can take as long as it is told to stop.
final class RecordingAgent: AgentRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@MainActor @Sendable (AgentStatus) -> Void)?
    private var log: [String] = []
    /// How long `stop()` takes, in seconds.
    let stopTakes: Double

    init(stopTakes: Double = 0) { self.stopTakes = stopTakes }

    var onStatus: (@MainActor @Sendable (AgentStatus) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    var calls: [String] { lock.withLock { log } }
    private func record(_ call: String) { lock.withLock { log.append(call) } }

    func start() async { record("start") }
    func stop() async {
        if stopTakes > 0 { try? await Task.sleep(nanoseconds: UInt64(stopTakes * 1_000_000_000)) }
        record("stop")
    }
    func halt() { record("halt") }
    func setMuted(_ muted: Bool) { record("mute \(muted)") }
    func send(text: String) async { record("send \(text)") }

    /// What the real agent does on every change: report on the main actor.
    @MainActor func report(_ status: AgentStatus) { onStatus?(status) }
}

/// A yes or no that a task can set and the test can read. Main actor only.
@MainActor
private final class Flag {
    var value = false
}

extension SelfTest {
    static func driver(_ t: inout TestLog) {
        t.group("agent driver")
        var made: [RecordingAgent] = []
        var stopTakes = 0.0
        let config = SessionConfig(aws: AWSSettings(), voice: "matthew", visionModel: nil)
        var configsSeen: [SessionConfig] = []
        var failures: [@Sendable (String) -> Void] = []
        var notes: [@Sendable (String) -> Void] = []
        let driver = AgentDriver(
            config: { config },
            make: { config, reports in
                configsSeen.append(config)
                let agent = RecordingAgent(stopTakes: stopTakes)
                made.append(agent)
                failures.append(reports.fail)
                notes.append(reports.note)
                return agent
            })
        var changes: [AgentStatus] = []
        driver.onChange = { changes.append($0) }

        t.check(!driver.isRunning, "starts off")
        driver.start()
        t.equal(driver.status.phase, .connecting, "Start shows connecting at once, before the agent has said anything")
        t.check(driver.isRunning, "and counts as running")
        t.equal(configsSeen, [config], "the agent is built with the current settings")
        wait { made[0].calls.contains("start") }
        t.equal(made[0].calls, ["mute false", "start"], "the agent is started, off the main thread")
        driver.start()
        t.equal(made.count, 1, "Start while running does not start a second session")

        made[0].report(AgentStatus(phase: .listening))
        t.equal(driver.status.phase, .listening, "the agent's status is shown")
        let before = changes.count
        made[0].report(AgentStatus(phase: .listening, micLevel: 0.8, speakerLevel: 0.3))
        made[0].report(AgentStatus(phase: .listening, micLevel: 0.2))
        t.equal(changes.count, before, "a change of level alone does not rebuild the interface")
        driver.levels.tick()
        t.equal(driver.levels.mic.latest, 0.8, "the levels go to the waveform instead, loudest since the last tick")
        t.equal(driver.levels.speaker.latest, 0.3, "the speaker's too")

        // Esc twice.
        driver.halt()
        wait { made[0].calls.contains("halt") }
        t.check(made[0].calls.contains("halt"), "Esc twice reaches the agent")
        t.equal(driver.status.notice, "Stopped.", "and is acknowledged on the display")
        t.check(driver.isRunning, "the session stays on")

        // Mute: one fact, shown the same in the menu, on the display and in the menu bar.
        func muteShown() -> (menu: Bool, display: Bool, glyph: Bool) {
            let display = HUDDisplay(status: driver.status)
            let menu = MenuModel.entries(MenuState(display: display)).first { $0.kind == .action(.mute) }?.checked ?? false
            return (menu, display.muted, StatusItemController.glyph(for: display) == .muted)
        }
        t.check(muteShown() == (false, false, false), "not muted to begin with, everywhere")
        driver.toggleMute()
        t.check(driver.status.muted, "Mute shows at once")
        t.check(muteShown() == (true, true, true), "and the menu, the display and the menu-bar glyph all say so")
        t.equal(HUDDisplay(status: driver.status).title, "MUTED", "the display's word is MUTED")
        wait { made[0].calls.contains("mute true") }
        t.check(made[0].calls.contains("mute true"), "and reaches the agent")
        // The agent confirms it in its own status; from then on the agent's word is what is shown.
        made[0].report(AgentStatus(phase: .listening, muted: true))
        wait(1.2) { false }
        made[0].report(AgentStatus(phase: .hearing, muted: false))
        t.check(muteShown() == (false, false, false), "if the agent says the microphone is open again, all three follow")
        t.equal(driver.status.phase, .hearing, "with the rest of its status")
        driver.toggleMute()
        t.check(muteShown() == (true, true, true), "the next toggle mutes again: it follows what is shown, not a stale wish")
        driver.setMuted(false)
        made[0].report(AgentStatus(phase: .listening))

        // A note from a part of the session (echo cancelling is off): shown for a while, nothing stopped.
        notes[0]("Echo cancelling is off.")
        wait { driver.status.notice == "Echo cancelling is off." }
        t.equal(driver.status.notice, "Echo cancelling is off.", "a note from a part of the session is shown")
        t.check(driver.isRunning, "and the session carries on")

        // Stop never waits for the agent.
        stopTakes = 1
        driver.stop()
        driver.start()
        wait { made.count == 2 && made[1].calls.contains("start") }
        made[1].report(AgentStatus(phase: .speaking, saying: "hello"))
        let clock = Date()
        driver.stop()
        t.check(Date().timeIntervalSince(clock) < 0.05, "Stop returns at once although the agent takes a second to stop")
        t.equal(driver.status.phase, .off, "and the display shows off at once")
        t.check(!made[1].calls.contains("stop"), "while the agent is in fact still stopping")
        made[1].report(AgentStatus(phase: .speaking, saying: "still talking"))
        t.equal(driver.status.phase, .off, "what a stopped agent still reports is ignored")
        stopTakes = 0

        // A typed request with no session: start one, send when it is listening.
        driver.send(text: "  open mail \n")
        t.equal(made.count, 3, "typing with no session starts one")
        wait(4) { made[2].calls.contains("start") }
        t.check(!made[2].calls.contains { $0.hasPrefix("send") }, "the text is held until the session is listening")
        made[2].report(AgentStatus(phase: .listening))
        wait { made[2].calls.contains("send open mail") }
        t.check(made[2].calls.contains("send open mail"), "then sent, trimmed")
        driver.send(text: "and calendar")
        wait { made[2].calls.contains("send and calendar") }
        t.check(made[2].calls.contains("send and calendar"), "typing during a session goes straight to it")
        driver.send(text: "   ")
        t.equal(made[2].calls.filter { $0.hasPrefix("send") }.count, 2, "blank text is not sent")

        // A failure ends "running"; Start makes a new session and lets go of the failed one.
        made[2].report(AgentStatus(phase: .error, error: "The stream closed."))
        t.check(!driver.isRunning, "a failed session is not running")
        driver.halt()
        t.check(!made[2].calls.contains("halt"), "Esc twice does nothing when nothing is running")
        driver.toggle()
        t.equal(made.count, 4, "Start after a failure makes a new session")
        wait { made[2].calls.contains("stop") && made[3].calls.contains("start") }
        t.check(made[2].calls.contains("stop"), "and the failed one is told to stop")
        t.check(made[3].calls.contains("start"), "the new one starts")

        // The agent ends the session by itself.
        made[3].report(AgentStatus(phase: .off))
        t.check(!driver.isRunning, "a session that ends by itself is seen as off")

        // Muted before Start.
        driver.setMuted(true)
        t.check(driver.status.muted, "Mute can be set while off")
        driver.start()
        // The real agent reports "off, muted" when it is muted before it runs, then "connecting".
        made[4].report(AgentStatus(phase: .off, muted: true))
        t.equal(driver.status.phase, .connecting, "an agent that says off while it is still starting does not blank the display")
        made[4].report(AgentStatus(phase: .connecting, muted: true))
        wait { made[4].calls.contains("start") }
        wait(0.1) { false }
        t.equal(driver.status.phase, .connecting, "nor afterwards, once it has said it is connecting")
        t.equal(Array(made[4].calls.prefix(2)), ["mute true", "start"], "and is given to the next session before it starts")

        // A failure the agent did not report itself (the microphone went away).
        made[4].report(AgentStatus(phase: .listening, muted: true))
        failures[4]("The microphone could not be opened.")
        wait { !driver.isRunning }
        t.equal(driver.status.error, "The microphone could not be opened.", "a failure reported by a part is shown in its own words")
        t.equal(driver.status.phase, .error, "as an error")
        wait { made[4].calls.contains("stop") }
        t.check(made[4].calls.contains("stop"), "and the session is stopped")
        failures[3]("an old session's failure")
        wait(0.1) { false }
        t.equal(driver.status.error, "The microphone could not be opened.", "a failure from a session that is no longer the current one is ignored")
        driver.setMuted(false)
        driver.start()
        wait { made.count == 6 && made[5].calls.contains("start") }

        // Quit.
        let finished = Flag()
        Task {
            await driver.shutdown()
            finished.value = true
        }
        wait { finished.value }
        t.check(finished.value && made[5].calls.contains("stop"), "shutdown returns once the agent has stopped")

        // An agent that never gets going: off is shown once its start has returned, not before and not never.
        driver.start()
        made[6].report(AgentStatus(phase: .off))
        t.equal(driver.status.phase, .connecting, "off during the start is held back")
        wait { driver.status.phase == .off }
        t.equal(driver.status.phase, .off, "and shown if it is still off when the start has returned")
        t.check(!driver.isRunning, "so Start can be pressed again")
    }
}
