// Microphone in and the model's voice out on one engine with Apple's voice
// processing, so the model does not hear itself on speakers and the user can
// talk over it.
import AVFoundation
import CoreAudio
import Foundation
import SonicAudioObjC
import SuperSonicTypes

/// A failure in plain words, with the fix where it is known.
public struct SonicAudioError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let description: String
    public var errorDescription: String? { description }

    public init(_ description: String) { self.description = description }
}

/// The model's voice that has been handed over and not yet heard. It is the
/// one source of truth for `isPlaying`, and it is what a new engine plays
/// after the sound hardware changed.
struct PlaybackQueue<Buffer> {
    private(set) var waiting: [(id: Int, buffer: Buffer)] = []
    /// Moves on with every flush and every engine that goes away: a "played"
    /// notice for an older schedule no longer counts.
    private(set) var generation = 0
    /// When it last ran empty.
    private(set) var idleSince = 0.0
    /// When voice was last added, or last reported as heard.
    private(set) var movedAt = 0.0
    private var lastID = 0
    private var lengths: [Int: Double] = [:]

    var isPlaying: Bool { !waiting.isEmpty }
    /// Seconds of voice still to be heard.
    var owed: Double { waiting.reduce(0) { $0 + (lengths[$1.id] ?? 0) } }

    mutating func add(_ buffer: Buffer, seconds: Double = 0, now: Double = 0) -> (id: Int, generation: Int) {
        lastID += 1
        waiting.append((lastID, buffer))
        lengths[lastID] = seconds
        movedAt = now
        return (lastID, generation)
    }

    /// Voice is waiting and none of it has been reported as heard for longer than the
    /// next piece lasts plus `slack`: the speaker has stalled. Seen live: the app
    /// believed it was speaking for 103 seconds after 12 seconds of words, and held
    /// back everything it had to say next.
    func stalled(now: Double, slack: Double) -> Bool {
        guard let next = waiting.first else { return false }
        return now - movedAt > (lengths[next.id] ?? 0) + slack
    }

    /// Something is being done about a stall: give it the same patience again.
    mutating func nudged(now: Double) { movedAt = now }

    /// This buffer has sounded, and so has everything queued before it. A
    /// player also reports its buffers when its engine is stopped under it
    /// (the sound hardware changed): those were cut off, not heard, and wait
    /// for the next engine.
    mutating func played(id: Int, generation: Int, engineRunning: Bool = true, now: Double) {
        guard engineRunning, generation == self.generation, let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        for gone in waiting[...i] { lengths[gone.id] = nil }
        waiting.removeFirst(i + 1)
        movedAt = now
        if waiting.isEmpty { idleSince = now }
    }

    /// The user interrupted: nothing of it is to be heard.
    mutating func flush(now: Double) {
        waiting.removeAll()
        lengths.removeAll()
        generation += 1
        idleSince = now
        movedAt = now
    }

    /// The engine is going away with buffers still scheduled on it. They stay
    /// here for the next engine; what the old one reports no longer counts.
    mutating func engineGone() { generation += 1 }
}

/// Whether the microphone goes to the model. When it does not, silence goes in
/// its place, so the stream keeps its time and stays alive.
struct MicGate {
    /// Half duplex: the room and the output buffer still hold the voice this long after the last buffer played out.
    static let tail = 0.3
    /// The echo canceller learns the room from the first voice it plays. Until
    /// it has (about half a second, measured), the microphone stays closed.
    static let warmUp = 0.6

    var muted = false
    /// Voice processing could not start: closed while the model's voice plays. No barge-in.
    var halfDuplex = false
    /// A new echo canceller has not heard any voice yet.
    var warmUpDue = false
    var warmUntil = 0.0

    /// The model's voice starts: a new canceller gets its moment.
    mutating func voiceStarts(now: Double) {
        guard warmUpDue else { return }
        warmUpDue = false
        warmUntil = now + Self.warmUp
    }

    /// `quietFor`: seconds since the last of the model's voice played out.
    func open(playing: Bool, quietFor: Double, now: Double) -> Bool {
        if muted { return false }
        if halfDuplex { return !playing && quietFor >= Self.tail }
        return now >= warmUntil
    }
}

/// Microphone in and voice out, echo-cancelled. Always on while a session
/// runs: this is a continuous conversation, there is no push to talk.
///
/// Every engine call runs on one queue of its own, never on the caller's
/// thread: voice processing takes most of a second to start, and a device that
/// is going away can make a call wait. When the sound hardware changes under
/// the running engine (headphones in or out, another default device, another
/// sample rate) the engine is built again for what is there now and the
/// session carries on, including the voice that had not been heard yet.
///
/// Extras to the `AudioIO` contract: `setMuted`, `isMuted`, `isHalfDuplex`,
/// `onFailure`.
public final class VoiceProcessingAudio: AudioIO, @unchecked Sendable {
    public static let noPermission =
        "SuperSonic may not use the microphone. Turn it on in System Settings > Privacy & Security > Microphone, then start again."
    public static let cannotOpen =
        "The microphone could not be opened. Check the sound input in System Settings > Sound, then start again."

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    enum HardwareEvent { case configuration, defaultDevice }

    /// Tests point the engine at chosen devices here, right after voice
    /// processing is set, without touching the system's defaults.
    var prepare: ((AVAudioEngine, _ voiceProcessing: Bool) -> Void)?
    /// Tests look at what is rendered for the speakers, and when.
    var onOutput: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?

    let work = DispatchQueue(label: "supersonic.audio")
    private let lock = NSLock()
    // Under `lock`: shared with the audio threads and the callers' threads.
    private var input: (@Sendable (Data) -> Void)?
    private var level: (@Sendable (Float, Float) -> Void)?
    private var failure: (@Sendable (String) -> Void)?
    private var capturing = false
    private var epoch = 0  // start, stop and every hardware change move it on; queued work for an older one drops out
    private var converter: (format: AVAudioFormat, pcm: InputConverter)?
    private var chunker = Chunker()
    private var queue = PlaybackQueue<AVAudioPCMBuffer>()
    private var carry: UInt8?  // half of a sample that was cut in two between chunks
    var gate = MicGate()
    private var meter = LevelMeter()
    private var ticker: DispatchSourceTimer?
    private var stallTries = 0  // cures tried for the voice that is waiting now
    private var notes: (@Sendable (String) -> Void)?
    // On `work` only.
    private(set) var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var built: AVAudioFormat?  // the input format the engine was built for
    private var scheduledThrough = 0  // ids are handed to the player in order, once per engine
    private var observer: NSObjectProtocol?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    /// False in tests that run the speaker side on a real engine: the microphone is never opened.
    private let microphone: Bool

    // MARK: - AudioIO

    public var onInput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { input } }
        set { lock.withLock { input = newValue } }
    }

    public var onLevel: (@Sendable (Float, Float) -> Void)? {
        get { lock.withLock { level } }
        set { lock.withLock { level = newValue } }
    }

    /// The microphone could not be opened, or not reopened after the hardware
    /// changed. One plain sentence; audio has stopped. Not on the main thread.
    public var onFailure: (@Sendable (String) -> Void)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }

    /// Things worth a line in a log: the sound hardware changed, the speaker stalled and
    /// what was done about it. One plain sentence each. Not on the main thread.
    public var onNote: (@Sendable (String) -> Void)? {
        get { lock.withLock { notes } }
        set { lock.withLock { notes = newValue } }
    }

    public var isPlaying: Bool { lock.withLock { queue.isPlaying } }
    public var isMuted: Bool { lock.withLock { gate.muted } }
    /// Voice processing could not start on these devices: the microphone is
    /// closed while the model speaks, so the user cannot talk over it.
    public var isHalfDuplex: Bool { lock.withLock { gate.halfDuplex } }

    public convenience init() { self.init(microphone: true) }

    init(microphone: Bool) {
        self.microphone = microphone
        // The engine's own notice does not always come when the default device moves: ask the system as well.
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.hardwareChanged(.defaultDevice) }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, work, block) == noErr {
                listeners.append((address, block))
            }
        }
    }

    deinit {
        ticker?.cancel()
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, work, block)
        }
    }

    /// Opens the microphone and the speakers. It returns at once: voice
    /// processing needs most of a second, and audio queued meanwhile plays
    /// when it is up. It throws only what is known right away (no permission);
    /// a microphone that cannot be opened is reported through `onFailure`.
    public func start() throws {
        if microphone {
            let permission = AVCaptureDevice.authorizationStatus(for: .audio)
            if permission == .denied || permission == .restricted { throw SonicAudioError(Self.noPermission) }
        }
        guard let mine = begin() else { return }
        work.async { [self] in
            if microphone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                // The first start makes macOS ask. The engine waits for the answer here, off the caller's thread.
                let answered = DispatchSemaphore(value: 0)
                AVCaptureDevice.requestAccess(for: .audio) { _ in answered.signal() }
                answered.wait()
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return failed(mine, Self.noPermission) }
            }
            open(mine, attempt: 1)
        }
    }

    /// From here on audio is taken and queued; the engine follows. nil when already started.
    func begin() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard !capturing else { return nil }
        capturing = true
        chunker.reset()
        meter.reset()
        epoch += 1
        // The display's levels, 25 a second for as long as the session runs.
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "supersonic.audio.levels"))
        t.schedule(deadline: .now() + LevelMeter.interval, repeating: LevelMeter.interval, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        ticker = t
        return epoch
    }

    private func tick() {
        let now = Self.now
        lock.lock()
        let pair = meter.next()
        let level = self.level
        if !queue.isPlaying { stallTries = 0 }
        var cure: StallCure?
        var owed = 0.0
        var mine = 0
        if capturing, queue.stalled(now: now, slack: Self.stallSlack) {
            cure = Self.cure(afterTries: stallTries)
            stallTries += 1
            owed = queue.owed
            if cure == .rebuild {
                queue.nudged(now: now)
                epoch += 1
                mine = epoch
            } else {
                queue.flush(now: now)
                carry = nil
            }
        }
        let notes = self.notes
        lock.unlock()
        level?(pair.mic, pair.speaker)
        guard let cure else { return }
        let waited = String(format: "%.1f", owed)
        switch cure {
        case .rebuild:
            notes?("The speaker stopped with \(waited) seconds of voice still to play. Starting the sound engine again.")
            work.async { [self] in open(mine, attempt: 1) }
        case .drop:
            notes?("The speaker stopped again. \(waited) seconds of voice were dropped so the conversation can go on.")
            work.async { [self] in
                guard let player else { return }
                try? Self.guarded {
                    player.stop()
                    if self.engine?.isRunning == true { player.play() }
                }
            }
        }
    }

    /// Returns at once; the engine is taken down behind it. Nothing queued is played.
    public func stop() {
        let now = Self.now
        lock.lock()
        capturing = false
        epoch += 1
        queue.flush(now: now)
        carry = nil
        ticker?.cancel()
        ticker = nil
        lock.unlock()
        work.async { [self] in close() }
    }

    /// The model's voice arrives faster than it is spoken: it queues and plays
    /// back to back. Before `start` and after `stop` it is dropped.
    public func play(_ pcm: Data) {
        let now = Self.now
        lock.lock()
        guard capturing else { lock.unlock(); return }
        // The network cuts PCM16 where it likes: half a sample waits for its other half.
        var bytes = carry.map { Data([$0]) + pcm } ?? pcm
        carry = bytes.count % 2 == 1 ? bytes.popLast() : nil
        guard let buffer = PCM.buffer(bytes) else { lock.unlock(); return }
        let seconds = buffer.format.sampleRate > 0 ? Double(buffer.frameLength) / buffer.format.sampleRate : 0
        let (id, generation) = queue.add(buffer, seconds: seconds, now: now)
        gate.voiceStarts(now: now)
        lock.unlock()
        work.async { [self] in schedule(id, buffer, generation) }
    }

    /// The user interrupted: nothing queued is heard, and `isPlaying` is false from here on.
    public func flush() {
        let now = Self.now
        lock.lock()
        queue.flush(now: now)
        carry = nil
        lock.unlock()
        work.async { [self] in
            guard let player else { return }
            try? Self.guarded {
                player.stop()
                if self.engine?.isRunning == true { player.play() }
            }
        }
    }

    /// Muted, silence goes to the model in place of the microphone, so the stream stays alive.
    public func setMuted(_ muted: Bool) { lock.withLock { gate.muted = muted } }

    // MARK: - Microphone (the tap's thread)

    private func tapped(_ buf: AVAudioPCMBuffer) {
        if lock.withLock({ capturing }) { handle(buf) }
    }

    /// Tests feed generated buffers here without a microphone.
    func handle(_ buf: AVAudioPCMBuffer) {
        let now = Self.now
        lock.lock()
        // Made from the buffers themselves, so it can never disagree with what the hardware delivers.
        if converter?.format != buf.format { converter = InputConverter(from: buf.format).map { (buf.format, $0) } }
        let chunks = chunker.push(converter?.pcm.convert(buf) ?? [])
        let open = gate.open(playing: queue.isPlaying, quietFor: now - queue.idleSince, now: now)
        let sent = chunks.map { open ? $0 : [Int16](repeating: 0, count: $0.count) }
        for chunk in sent { meter.heard(PCM.level(chunk)) }
        let input = self.input
        lock.unlock()
        for chunk in sent { input?(PCM.data(chunk)) }
    }

    /// What is rendered for the speakers (the mixer's tap): the speaker level for the display, one per 40 ms.
    private func rendered(_ buf: AVAudioPCMBuffer, _ when: AVAudioTime) {
        if let samples = buf.floatChannelData?[0], buf.frameLength > 0 {
            let slice = max(1, Int(buf.format.sampleRate * LevelMeter.interval))
            var levels: [Float] = []
            for start in stride(from: 0, to: Int(buf.frameLength), by: slice) {
                let end = min(start + slice, Int(buf.frameLength))
                var sum: Float = 0
                for i in start..<end { sum += samples[i] * samples[i] }
                levels.append(PCM.level(rms: (sum / Float(end - start)).squareRoot()))
            }
            lock.withLock { meter.rendered(levels) }
        }
        onOutput?(buf, when)
    }

    // MARK: - The engine (on `work`)

    private func open(_ mine: Int, attempt: Int) {
        guard current(mine) else { return }  // stopped since, or a newer change is on its way
        close()
        var half = false
        do {
            try build(voiceProcessing: microphone)
        } catch {
            // No echo cancellation on these devices: half duplex rather than a model that hears itself.
            if (try? build(voiceProcessing: false)) != nil {
                half = true
            } else if let wait = Self.retry(afterFailed: attempt) {
                work.asyncAfter(deadline: .now() + wait) { [self] in open(mine, attempt: attempt + 1) }
                return
            } else {
                return failed(mine, Self.cannotOpen)
            }
        }
        let now = Self.now
        lock.lock()
        // What was queued while the engine was starting, or not yet heard on the one before.
        let pending = queue.waiting
        let generation = queue.generation
        gate.halfDuplex = half
        gate.warmUpDue = !half
        gate.warmUntil = 0
        if !pending.isEmpty { gate.voiceStarts(now: now) }
        queue.nudged(now: now)
        let notes = self.notes
        lock.unlock()
        notes?(half ? "The sound engine is running without echo cancelling." : "The sound engine is running.")
        for (id, buffer) in pending { schedule(id, buffer, generation) }
    }

    private func build(voiceProcessing: Bool) throws {
        let e = AVAudioEngine()
        let p = AVAudioPlayerNode()
        var format: AVAudioFormat?
        try Self.guarded {
            if self.microphone {
                let input = e.inputNode
                if voiceProcessing {
                    try input.setVoiceProcessingEnabled(true)
                    // Voice processing turns other apps' sound down while it runs. The least macOS offers,
                    // so the user's music is not flattened.
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                }
                self.prepare?(e, voiceProcessing)
                let f = input.outputFormat(forBus: 0)
                guard Self.usable(f) else { throw SonicAudioError("the input has no format") }
                // The tap takes whatever the input delivers (format nil): a tap format can never disagree with the hardware.
                input.installTap(onBus: 0, bufferSize: 960, format: nil) { [weak self] buf, _ in self?.tapped(buf) }
                format = f
            }
            // The model's voice on the same engine: it is what the echo canceller subtracts.
            e.attach(p)
            e.connect(p, to: e.mainMixerNode, format: PCM.playable)
            if voiceProcessing, let f = format {
                // The voice-processing unit runs both directions at one rate; a mixer left at another does not start.
                let channels = max(1, e.outputNode.inputFormat(forBus: 0).channelCount)
                guard let out = AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: channels) else {
                    throw SonicAudioError("the output has no format")
                }
                e.connect(e.mainMixerNode, to: e.outputNode, format: out)
            }
            e.mainMixerNode.installTap(onBus: 0, bufferSize: 960, format: nil) { [weak self] buf, when in self?.rendered(buf, when) }
            try e.start()
            p.play()
        }
        engine = e
        player = p
        built = format
        scheduledThrough = 0
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
            self?.work.async { self?.hardwareChanged(.configuration) }
        }
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        // Stopping the player reports its buffers as played: they were not, and the next engine plays them.
        lock.withLock { queue.engineGone() }
        if let e = engine {
            try? Self.guarded {
                if self.microphone { e.inputNode.removeTap(onBus: 0) }
                e.mainMixerNode.removeTap(onBus: 0)
                self.player?.stop()
                e.stop()
            }
        }
        engine = nil
        player = nil
        built = nil
    }

    private func schedule(_ id: Int, _ buffer: AVAudioPCMBuffer, _ generation: Int) {
        // Not while the engine is starting or being built again: `open` schedules what waited.
        guard let player, engine?.isRunning == true, id > scheduledThrough,
              lock.withLock({ queue.generation == generation }) else { return }
        scheduledThrough = id
        do {
            try Self.guarded {
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak engine] _ in
                    // The player gives this notice while holding a lock of its own, and `player.stop()`
                    // (the user talked over the voice) waits for that lock while holding the engine's.
                    // Asking the engine anything from here jams both for good: seen live, no sound for
                    // the rest of the session. So nothing is asked here; the question goes to `work`.
                    self?.work.async {
                        guard let self else { return }
                        let (running, now) = (engine?.isRunning == true, Self.now)
                        self.lock.withLock { self.queue.played(id: id, generation: generation, engineRunning: running, now: now) }
                    }
                }
                if !player.isPlaying { player.play() }
            }
        } catch {
            // It will never be heard: do not leave `isPlaying` waiting for it.
            let now = Self.now
            lock.withLock { queue.played(id: id, generation: generation, now: now) }
        }
    }

    func hardwareChanged(_ event: HardwareEvent) {
        guard let e = engine else { return }
        // Asked before `lock` is taken: nothing of the engine's is ever called while holding it.
        let same = !microphone || built == e.inputNode.outputFormat(forBus: 0)
        let running = e.isRunning
        lock.lock()
        let reopen = Self.reopens(event, capturing: capturing, engineRunning: running, sameFormat: same)
        if reopen { epoch += 1 }
        let mine = epoch
        lock.unlock()
        guard reopen else { return }
        lock.withLock { notes }?(event == .defaultDevice ? "The sound device changed. Starting the sound engine again." : "The sound hardware changed its settings. Starting the sound engine again.")
        // One change brings several notices (the engine's and the system's): let them settle, the newest wins.
        work.asyncAfter(deadline: .now() + 0.3) { [self] in open(mine, attempt: 1) }
    }

    private func failed(_ mine: Int, _ reason: String) {
        let now = Self.now
        lock.lock()
        let stillMine = epoch == mine
        if stillMine {
            capturing = false
            queue.flush(now: now)
            ticker?.cancel()
            ticker = nil
        }
        let failure = self.failure
        lock.unlock()
        guard stillMine else { return }
        close()
        failure?(reason)
    }

    private func current(_ mine: Int) -> Bool { lock.withLock { capturing && epoch == mine } }

    // MARK: - Decisions (no hardware)

    /// How long voice may wait unheard, beyond its own length, before the speaker counts
    /// as stalled. Starting voice processing takes most of a second; this is well past it.
    static let stallSlack = 4.0

    enum StallCure: Equatable {
        /// Build the engine again: what waited is played on the new one.
        case rebuild
        /// That was tried: drop the voice, so the conversation can go on.
        case drop
    }

    /// The first stall of a stretch of voice is answered by building the engine again;
    /// if the same voice stalls again, it is dropped rather than waited on for ever.
    static func cure(afterTries tries: Int) -> StallCure { tries == 0 ? .rebuild : .drop }

    /// A format an engine can be built on. A device on its way in or out reports none (0 Hz, no channels).
    static func usable(_ format: AVAudioFormat) -> Bool { format.sampleRate > 0 && format.channelCount > 0 }

    /// Whether a hardware notice means building the engine again. A new
    /// default device always does: the engine would carry on with the old
    /// one. The engine's own notice does when it stopped the engine or
    /// changed what the input delivers; one also comes while voice processing
    /// starts, and building again for that would never end.
    static func reopens(_ event: HardwareEvent, capturing: Bool, engineRunning: Bool, sameFormat: Bool) -> Bool {
        guard capturing else { return false }
        switch event {
        case .defaultDevice: return true
        case .configuration: return !engineRunning || !sameFormat
        }
    }

    /// Seconds to wait before trying to open the microphone again (a device
    /// that was just plugged in needs a moment), or nil to give up. Three
    /// tries in all: each costs most of a second, and the user should know
    /// within a few.
    static func retry(afterFailed attempt: Int) -> TimeInterval? { attempt < 3 ? 0.5 * Double(attempt) : nil }

    /// Runs `body`; an Objective-C exception inside it becomes an error
    /// instead of ending the app. AVAudioEngine raises them for a format the
    /// hardware cannot do or a device that went away.
    static func guarded(_ body: () throws -> Void) throws {
        var thrown: Error?
        var raised: NSError?
        let finished = SonicTry({
            do { try body() } catch { thrown = error }
        }, &raised)
        if !finished { throw SonicAudioError(raised?.localizedDescription ?? "the audio engine raised an exception") }
        if let thrown { throw thrown }
    }
}
