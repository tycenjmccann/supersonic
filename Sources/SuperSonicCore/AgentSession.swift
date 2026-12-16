// The running agent: the voice model, the microphone and speaker, and the
// tools, tied together. The app starts and stops it and shows its status.
//
// Three paths, kept apart so none waits on another:
// - audio: microphone chunks go straight to the voice session; the model's
//   voice goes straight to the speaker. Nothing on this path awaits a tool.
// - events: one task reads the voice session's events in order.
// - tools: one task runs tool calls one at a time, in the order they were
//   asked, and sends each result back once. (The model sometimes asks for two
//   in one turn; run side by side, the action would change the screen under
//   the look.)
// A slow clock (the ticker) does everything that depends on time passing.
import CoreGraphics
import Foundation
import SuperSonicTypes

public final class AgentSession: AgentRunning, @unchecked Sendable {
    let voice: VoiceSession
    let audio: AudioIO
    let runner: ToolRunner
    /// The safety state: confirmations, stop, the user's hands.
    public let gate: SafetyGate
    let options: AgentOptions
    /// True when the agent was given video parts: it then has record, watch and cut.
    let hasVideo: Bool
    /// True when the agent was given drawing parts: it then has draw.
    let hasDrawing: Bool

    let lock = NSLock()
    var state = State()
    var statusHandler: (@MainActor @Sendable (AgentStatus) -> Void)?
    var traceHandler: (@Sendable (AgentTrace) -> Void)?
    let statusOut: AsyncStream<AgentStatus>.Continuation
    var toolIn: AsyncStream<Queued>.Continuation?
    var tasks: [Task<Void, Never>] = []
    let progress: ProgressRelay

    /// A tool call waiting its turn, with its place in the burst it came in.
    struct Queued: Sendable {
        let call: ToolCall
        let batch: Int
        let index: Int
        let stale: Bool
    }

    struct State {
        var batch = 0
        var batchSize = 0
        var batchStale = false
        var batchSizes: [Int: Int] = [:]
        var lastCallAt = -1.0
        var lastResultAt = -1.0
        var status = AgentStatus()
        var running = false
        var connecting = false
        var userTalking = false
        /// The model's voice is coming in or still playing.
        var modelTalking = false
        /// A reply is owed: the user finished, or a tool result went in.
        var awaiting = false
        var awaitingSince = 0.0
        /// The model's turn has begun and not ended.
        var turnOpen = false
        var turnTouched = 0.0
        var toolsInFlight = 0
        var acting = false
        /// A tool result went in and the model has not answered: mid-chain.
        var afterTool = false
        /// After stop: the model's voice is dropped until the user asks for something.
        var quiet = false
        var said = ""
        var replyOpen = false
        var lastSaid = ""
        /// The last reply that was spoken to its end, and whether anything
        /// (the user, a tool) has happened since. The model sometimes says
        /// the same reply twice running, once per tool result.
        var finishedReply = ""
        var finishedReplyAt = -100.0
        var quietSinceReply = false
        var skippingReply = false
        var lastAudioAt = 0.0
        var lastUserVoiceAt = 0.0
        var lastModelVoiceAt = 0.0
        var lastLevelAt = 0.0
        var lastActivityRelay = 0.0
        var noticeAt = 0.0
        var notes: [String] = []
        var timing = TimingLog()
        var answered = Set<String>()
        var currentTool: Task<JSONValue, Never>?
        var race: FirstResult?
        var usage: (input: Int, output: Int) = (0, 0)
    }

    /// With `video`, the agent also has the video tools and the prompt section for them.
    public convenience init(voice: VoiceSession, audio: AudioIO, mac: MacControlling, sight: Sight, video: VideoParts? = nil, drawing: DrawParts? = nil) {
        self.init(voice: voice, audio: audio, mac: mac, sight: sight, video: video, drawing: drawing, options: AgentOptions())
    }

    public init(
        voice: VoiceSession, audio: AudioIO, mac: MacControlling, sight: Sight, video: VideoParts? = nil, drawing: DrawParts? = nil,
        options: AgentOptions
    ) {
        self.voice = voice
        self.audio = audio
        self.options = options
        hasVideo = video != nil
        hasDrawing = drawing != nil
        let gate = SafetyGate(clock: options.clock)
        self.gate = gate
        let relay = ProgressRelay()
        progress = relay
        runner = ToolRunner(
            mac: mac, sight: sight, gate: gate, options: options.runner, video: video, drawing: drawing, moreWaiting: { relay.moreWaiting() }
        ) { relay.send($0) }
        let (stream, continuation) = AsyncStream<AgentStatus>.makeStream(bufferingPolicy: .unbounded)
        statusOut = continuation
        // One task delivers every status on the main actor, so they arrive in the order they happened.
        Task { @MainActor [weak self] in
            for await status in stream {
                guard let self else { return }
                self.lock.withLock { self.statusHandler }?(status)
            }
        }
        relay.handler = { [weak self] update in self?.toolProgress(update) }
        // A background video job ends in a note.
        runner.jobs.onNote = { [weak self] text in self?.note(marked: text) }
        relay.waiting = { [weak self] in
            guard let self else { return false }
            return self.lock.withLock { self.state.toolsInFlight > 1 }
        }
    }

    deinit {
        statusOut.finish()
        toolIn?.finish()
        tasks.forEach { $0.cancel() }
    }

    // MARK: - AgentRunning

    public var onStatus: (@MainActor @Sendable (AgentStatus) -> Void)? {
        get { lock.withLock { statusHandler } }
        set { lock.withLock { statusHandler = newValue } }
    }

    public func start() async {
        let fresh = change { s -> Bool in
            guard !s.running else { return false }
            let muted = s.status.muted
            s = State()
            s.status.muted = muted
            s.running = true
            s.connecting = true
            return true
        }
        guard fresh else { return }

        let (calls, toolIn) = AsyncStream<Queued>.makeStream(bufferingPolicy: .unbounded)
        let events = voice.events
        var started = [
            Task { [weak self] in
                for await event in events {
                    guard let self else { return }
                    self.handle(event)
                }
                self?.streamEnded()
            },
            Task { [weak self] in
                for await call in calls {
                    guard let self else { return }
                    await self.runTool(call)
                }
            },
        ]
        if let beat = options.tick {
            started.append(Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: beat)
                    guard let self else { return }
                    await self.tick()
                }
            })
        }
        lock.withLock {
            self.toolIn = toolIn
            tasks = started
        }
        audio.onInput = { [weak self] pcm in self?.microphone(pcm) }
        audio.onLevel = { [weak self] mic, speaker in self?.levels(mic, speaker) }

        do {
            let spec = options.spec(video: hasVideo, drawing: hasDrawing)
            try await voice.start(system: spec.system, tools: spec.tools)
            try audio.start()
            let now = clockNow()
            change { s in
                s.connecting = false
                s.lastUserVoiceAt = now
                s.lastModelVoiceAt = now
            }
            trace(.info("connected"))
        } catch {
            await shutDown(error: Self.words(for: error))
        }
    }

    public func stop() async {
        await shutDown(error: nil)
    }

    /// Esc twice: stop the action in progress and everything queued, and go quiet.
    public func halt() {
        gate.halt()
        audio.flush()
        let (task, race) = change { s -> (Task<JSONValue, Never>?, FirstResult?) in
            s.quiet = true
            s.modelTalking = false
            s.replyOpen = false
            s.acting = false
            s.notes.removeAll()
            s.status.saying = ""
            s.status.target = nil
            s.status.doing = s.toolsInFlight > 0 ? "Stopped" : ""
            return (s.currentTool, s.race)
        }
        task?.cancel()
        // The tool loop moves on at once; whatever the stopped tool still returns is dropped.
        race?.finish(Reply.stopped)
        // A video job in the background stops too, and says nothing more.
        runner.jobs.cancel()
        trace(.halted)
    }

    public func setMuted(_ muted: Bool) {
        change { s in
            s.status.muted = muted
            if muted { s.status.micLevel = 0 }
        }
    }

    /// A request typed instead of spoken. Goes in at once.
    public func send(text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, lock.withLock({ state.running && !state.connecting }) else { return }
        let now = clockNow()
        audio.flush()  // the user has moved on from whatever was being said
        gate.userSpoke(text, typed: true)
        change { s in
            s.status.heard = text
            s.status.saying = ""
            s.status.error = nil
            s.quiet = false
            s.modelTalking = false
            s.replyOpen = false
            s.awaiting = true
            s.awaitingSince = now
            s.turnOpen = true
            s.turnTouched = now
            s.lastUserVoiceAt = now
            s.quietSinceReply = false
            s.timing.begin(at: now, typed: true, heard: text)
        }
        trace(.heard(text))
        stopIfAsked(text)
        await voice.sendText(text)
    }

    // MARK: - More than the contract

    /// Something the app wants the model to know and tell the user ("The
    /// download finished"). It waits until the model has finished speaking,
    /// no tool is running and the user is quiet: text sent while the model
    /// is replying cuts the reply off.
    public func note(_ text: String) {
        let clean = ScreenWords.plain(text, limit: 400)
        guard !clean.isEmpty else { return }
        change { s in if s.running { s.notes.append(clean) } }
    }

    /// A note worded by the app's own code, in which whatever came from
    /// outside (a video model's words, a file's name) is already between the
    /// data marks. It keeps its marks; `note` would take them out.
    func note(marked text: String) {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        change { s in if s.running { s.notes.append(line) } }
    }

    /// The user touched the mouse or keyboard (not SuperSonic's own input).
    /// Acting waits until their hands are still.
    public func userActivity() {
        gate.userActive()
        let now = clockNow()
        let relay = lock.withLock { () -> Bool in
            guard now - state.lastActivityRelay > 0.25 else { return false }
            state.lastActivityRelay = now
            return true
        }
        // What they did may have changed the screen: the kept snapshot is no longer good.
        if relay { Task { [runner] in await runner.screenChanged() } }
    }

    /// Tool calls, results, what was heard and said, as they happen.
    public var onTrace: (@Sendable (AgentTrace) -> Void)? {
        get { lock.withLock { traceHandler } }
        set { lock.withLock { traceHandler = newValue } }
    }

    public var status: AgentStatus { lock.withLock { state.status } }

    /// Per-turn timings so far.
    public var timings: [TurnTiming] {
        // A noise the service took for speech starts a turn that goes nowhere: leave those out.
        lock.withLock { state.timing.turns }.filter { !$0.heard.isEmpty || !$0.tools.isEmpty }
    }

    /// The newest token counts the service reported.
    public var usage: (input: Int, output: Int) { lock.withLock { state.usage } }

    // MARK: - Plumbing

    /// Every change to the state goes through here: the phase is worked out
    /// again and, if the status differs, it is published. Publishing inside
    /// the lock keeps statuses in the order the changes happened.
    @discardableResult
    func change<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let before = state.status
        let result = body(&state)
        state.status.phase = Self.phase(of: state)
        if state.status != before { statusOut.yield(state.status) }
        return result
    }

    static func phase(of s: State) -> AgentPhase {
        if s.status.error != nil { return .error }
        if !s.running { return .off }
        if s.connecting { return .connecting }
        if s.acting { return .acting }
        if s.userTalking { return .hearing }
        if s.modelTalking { return .speaking }
        if s.toolsInFlight > 0 || s.awaiting { return .thinking }
        return .listening
    }

    func trace(_ event: AgentTrace) {
        lock.withLock { traceHandler }?(event)
    }

    func shutDown(error: String?) async {
        let (wasRunning, held, toolIn, task, race) = lock.withLock { () -> (Bool, [Task<Void, Never>], AsyncStream<Queued>.Continuation?, Task<JSONValue, Never>?, FirstResult?) in
            let out = (state.running, tasks, self.toolIn, state.currentTool, state.race)
            tasks = []
            self.toolIn = nil
            return out
        }
        change { s in
            let muted = s.status.muted
            let timing = s.timing
            let usage = s.usage
            s = State()
            s.timing = timing
            s.usage = usage
            s.status.muted = muted
            s.status.error = error
        }
        task?.cancel()
        race?.finish(Reply.stopped)
        // A video job is dropped; a recording under way is finished and its file kept.
        runner.jobs.cancel()
        await runner.finishRecording()
        toolIn?.finish()
        held.forEach { $0.cancel() }
        audio.onInput = nil
        audio.onLevel = nil
        audio.flush()
        audio.stop()
        if wasRunning { await voice.stop() }
    }

    /// Now, on the clock the options name.
    func clockNow() -> Double { options.clock.now() }

    static func words(for error: Error) -> String {
        if let error = error as? MacControlError { return error.description }
        if let error = error as? LocalizedError, let text = error.errorDescription { return text }
        return String(describing: error)
    }
}
