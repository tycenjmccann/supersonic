// The app's one handle on the agent. Everything the interface does to an
// `AgentRunning` goes through here, for two reasons:
//
//   1. Nothing the agent does may freeze the interface. Every call into it
//      is made off the main thread, even the ones the contract says are
//      quick, so Stop, Mute and Quit answer at once whatever the network or
//      the audio is doing.
//   2. One place decides what "running" means, so the menu, the hotkeys and
//      the display never disagree.
import Foundation
import SuperSonicTypes

@MainActor
final class AgentDriver {
    /// The latest status, without the fast-changing levels (those go to `levels`).
    private(set) var status = AgentStatus()
    /// Called on every change except levels.
    var onChange: ((AgentStatus) -> Void)?
    let levels = LevelHistory()

    private let make: AgentMaker
    private let config: @MainActor () -> SessionConfig
    private var agent: AgentRunning?
    /// Counts sessions. A status from an agent that has been stopped or replaced is dropped.
    private var generation = 0
    private var stopping: Task<Void, Never>?
    private var wantsMuted = false
    /// Right after the user toggles mute, their choice is shown even if the agent has not caught up yet.
    private var muteHeldUntil = Date.distantPast
    private var pendingText: String?
    private var lastFromAgent = AgentStatus()
    /// True from Start until the agent's own `start()` has returned. An agent may report "off" in that time
    /// (setting mute on one that is not running yet does): that is not news, and must not blank the display.
    private var starting = false
    private var offWhileStarting: AgentStatus?
    private var localNotice: String?
    private var noticeTimer: Timer?
    /// Makes the log for a session that is starting, or nil when no log is kept. Asked at every Start.
    var makeLog: (@MainActor (SessionConfig) -> SessionLog?)?
    private var log: SessionLog?
    private var summary = SessionSummary()

    init(config: @escaping @MainActor () -> SessionConfig, make: @escaping AgentMaker) {
        self.config = config
        self.make = make
    }

    var isRunning: Bool { status.phase != .off && status.phase != .error }

    func toggle() {
        if isRunning { stop() } else { start() }
    }

    func start() {
        guard !isRunning else { return }
        // A session that ended in an error is still holding its parts: let go of them first.
        if let old = agent { stopping = Self.stopInBackground(old, after: stopping) }
        generation += 1
        let mine = generation
        let session = config()
        closeLog("a new session was started")
        let log = makeLog?(session)
        self.log = log
        var reports = SessionReports(
            fail: { [weak self] words in Task { @MainActor in self?.fail(words, from: mine) } },
            note: { [weak self] words in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.note(words, seconds: 6)
                }
            })
        // The agent's own account of what it did goes straight to the log, from whatever thread it happens on.
        if let log { reports.trace = { log.trace($0) } }
        summary = reports.summary
        let agent = make(session, reports)
        self.agent = agent
        agent.onStatus = { [weak self] status in self?.receive(status, from: mine) }
        levels.clear()
        let muted = wantsMuted
        let previous = stopping
        // Shown at once, before the agent has said anything, so a press always has a visible answer.
        lastFromAgent = AgentStatus(phase: .connecting, muted: muted)
        starting = true
        offWhileStarting = nil
        publish()
        Task.detached(priority: .userInitiated) { [weak self] in
            // The session before may still be letting go of the microphone. Wait a moment for it, not for ever.
            if let previous { await Self.wait(for: previous, atMost: 2) }
            agent.setMuted(muted)
            await agent.start()
            await self?.startReturned(mine)
        }
    }

    func stop() {
        pendingText = nil
        generation += 1  // whatever the old agent still reports is ignored from here on
        starting = false
        if let old = agent { stopping = Self.stopInBackground(old, after: stopping) }
        agent = nil
        levels.clear()
        localNotice = nil
        // Off is shown now; the agent finishes closing in the background.
        lastFromAgent = AgentStatus(phase: .off, muted: wantsMuted)
        publish()
        closeLog("Stop was pressed")
    }

    /// Esc twice: stop what it is doing on the Mac and go quiet, but stay connected.
    func halt() {
        guard let agent, isRunning else { return }
        log?.write("halt", "asked: stop what it is doing (Esc twice)")
        DispatchQueue.global(qos: .userInteractive).async { agent.halt() }
        note("Stopped.")
    }

    func setMuted(_ muted: Bool) {
        wantsMuted = muted
        muteHeldUntil = Date().addingTimeInterval(1)
        if let agent { DispatchQueue.global(qos: .userInitiated).async { agent.setMuted(muted) } }
        publish()
    }

    func toggleMute() { setMuted(!status.muted) }

    /// A typed request. Starts a session first when none is running.
    func send(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let agent, isRunning, status.phase != .connecting {
            log?.typed(trimmed)
            Task.detached(priority: .userInitiated) { await agent.send(text: trimmed) }
        } else {
            pendingText = trimmed  // sent as soon as the session is listening
            start()
        }
    }

    /// A short note from the app itself, shown where the agent's notices go.
    func note(_ text: String, seconds: TimeInterval = 2.5) {
        localNotice = text
        noticeTimer?.invalidate()
        noticeTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.localNotice = nil
                self?.publish()
            }
        }
        publish()
    }

    /// For Quit: stop the agent and return when it has let go. The caller puts a time limit on this.
    func shutdown() async {
        generation += 1
        starting = false
        guard let old = agent else { return }
        agent = nil
        lastFromAgent = AgentStatus(phase: .off, muted: wantsMuted)
        publish()
        closeLog("SuperSonic quit")
        await Self.stopInBackground(old, after: stopping).value
    }

    /// A part of the session failed in a way the agent itself did not report: stop it and say why.
    private func fail(_ words: String, from sender: Int) {
        guard sender == generation, let old = agent else { return }
        pendingText = nil
        generation += 1
        stopping = Self.stopInBackground(old, after: stopping)
        agent = nil
        levels.clear()
        lastFromAgent = AgentStatus(phase: .error, error: words, muted: wantsMuted)
        publish()
        closeLog("a part of the session failed")
    }

    /// The session is over: the agent's summary, the last line, and the file is closed.
    private func closeLog(_ reason: String) {
        guard let log else { return }
        self.log = nil
        log.close(reason: reason, summary: summary.text)
        summary = SessionSummary()  // lets go of the agent it was asking
    }

    // MARK: From the agent

    /// The agent's `start()` has come back: from here on "off" means off.
    private func startReturned(_ sender: Int) {
        guard sender == generation else { return }
        starting = false
        guard let off = offWhileStarting else { return }
        offWhileStarting = nil
        lastFromAgent = off
        publish()
    }

    private func receive(_ incoming: AgentStatus, from sender: Int) {
        guard sender == generation else { return }
        levels.note(mic: incoming.micLevel, speaker: incoming.speakerLevel)
        var quiet = incoming
        quiet.micLevel = 0
        quiet.speakerLevel = 0
        if starting {
            if quiet.phase == .off {
                offWhileStarting = quiet  // shown only if it is still the last word when start() returns
                return
            }
            offWhileStarting = nil
        }
        guard quiet != lastFromAgent else { return }
        lastFromAgent = quiet
        if quiet.phase == .listening, let text = pendingText, let agent {
            pendingText = nil
            log?.typed(text)
            Task.detached(priority: .userInitiated) { await agent.send(text: text) }
        }
        if quiet.phase == .off || quiet.phase == .error { pendingText = nil }
        publish()
        // The session ended without being asked to: the failure (or "off") is in the log by now; close it.
        if quiet.phase == .error { closeLog("the session ended with a failure") }
        if quiet.phase == .off { closeLog("the session ended by itself") }
    }

    private func publish() {
        var shown = lastFromAgent
        if Date() < muteHeldUntil || agent == nil { shown.muted = wantsMuted } else { wantsMuted = shown.muted }
        if shown.notice == nil, shown.phase != .off { shown.notice = localNotice }
        guard shown != status else { return }
        log?.status(from: status, to: shown)
        status = shown
        onChange?(shown)
    }

    // MARK: Off the main thread

    private nonisolated static func stopInBackground(_ agent: AgentRunning, after previous: Task<Void, Never>?) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            await previous?.value
            agent.halt()
            await agent.stop()
        }
    }

    private nonisolated static func wait(for task: Task<Void, Never>, atMost seconds: Double) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            await group.next()
            group.cancelAll()
        }
    }
}
