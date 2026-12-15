// A way for the real smoke run to look beneath the `AgentRunning` contract:
// is sound still playing, which tools did the model call, what is in the
// front window. The composition root fills it in when it builds the real
// parts; the running app never has one.
import Foundation
import SuperSonicTypes

@MainActor
final class SessionProbe {
    /// True while the model's voice is still queued or playing.
    var isPlaying: @Sendable () -> Bool = { false }
    /// True when echo cancelling could not start on the sound devices in use.
    var isHalfDuplex: @Sendable () -> Bool = { false }
    /// The Mac, through the contract: for reading the front window after an action.
    var mac: MacControlling?
    /// The vision model id actually called in this Region, once known.
    var visionModel = ""
    /// What the microphone has delivered so far in the current session.
    var microphone: @Sendable () -> MicrophoneFacts = { MicrophoneFacts() }
    /// Every trace line, on the main actor.
    var onTrace: ((TraceLine) -> Void)?

    /// For a part that reports from its own threads.
    nonisolated var sink: @Sendable (TraceLine) -> Void {
        { line in Task { @MainActor in self.onTrace?(line) } }
    }
}

/// What the microphone delivered, measured on the audio itself rather than on the display's level (which is zero
/// for anything quieter than -50 dBFS, so a silent room at night shows nothing).
struct MicrophoneFacts: Sendable, Equatable {
    var chunks = 0
    var samples = 0
    /// The quietest and loudest chunk, in dBFS (0 is full scale; digital silence is -120 here).
    var quietest: Float = 0
    var loudest: Float = -120
    /// Chunks that were digital silence: every sample zero.
    var silent = 0
}

/// Sits between the agent and the audio for the real smoke run only, passing everything through unchanged and
/// counting what the microphone delivers.
final class TappedAudio: AudioIO, @unchecked Sendable {
    private let inner: AudioIO
    private let lock = NSLock()
    private var input: (@Sendable (Data) -> Void)?
    private var measured = MicrophoneFacts()

    init(_ inner: AudioIO) {
        self.inner = inner
        inner.onInput = { [weak self] pcm in self?.heard(pcm) }
    }

    var facts: MicrophoneFacts { lock.withLock { measured } }

    var onInput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { input } }
        set { lock.withLock { input = newValue } }
    }

    var onLevel: (@Sendable (Float, Float) -> Void)? {
        get { inner.onLevel }
        set { inner.onLevel = newValue }
    }

    var isPlaying: Bool { inner.isPlaying }
    func start() throws { try inner.start() }
    func play(_ pcm: Data) { inner.play(pcm) }
    func flush() { inner.flush() }
    func stop() { inner.stop() }

    private func heard(_ pcm: Data) {
        var sum = 0.0
        var count = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            count = samples.count
            for sample in samples {
                let value = Double(Int16(littleEndian: sample)) / 32768
                sum += value * value
            }
        }
        let rms = count > 0 ? (sum / Double(count)).squareRoot() : 0
        let level = rms > 0 ? Float(max(-120, 20 * log10(rms))) : -120
        let next = lock.withLock { () -> (@Sendable (Data) -> Void)? in
            measured.chunks += 1
            measured.samples += count
            if rms == 0 { measured.silent += 1 }
            measured.quietest = min(measured.quietest, level)
            measured.loudest = max(measured.loudest, level)
            return input
        }
        next?(pcm)
    }
}

/// Stands in for the microphone and the speakers in a real smoke run that must make no sound and must not open
/// the microphone (both are in use). It hears nothing and plays nothing, but keeps time as if the
/// voice had been played, so the agent's phases and timings come out as they would.
final class SilentAudio: AudioIO, @unchecked Sendable {
    private let lock = NSLock()
    private var input: (@Sendable (Data) -> Void)?
    private var level: (@Sendable (Float, Float) -> Void)?
    /// When the voice queued so far would have finished playing (system uptime).
    private var playsUntil: TimeInterval = 0
    /// 24 kHz, 16 bits, one channel.
    private static let bytesPerSecond = 48_000.0

    var onInput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { input } }
        set { lock.withLock { input = newValue } }
    }

    var onLevel: (@Sendable (Float, Float) -> Void)? {
        get { lock.withLock { level } }
        set { lock.withLock { level = newValue } }
    }

    var isPlaying: Bool { lock.withLock { ProcessInfo.processInfo.systemUptime < playsUntil } }

    func start() throws {}

    func play(_ pcm: Data) {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            playsUntil = max(playsUntil, now) + Double(pcm.count) / Self.bytesPerSecond
        }
    }

    func flush() { lock.withLock { playsUntil = 0 } }
    func stop() { lock.withLock { playsUntil = 0 } }
}
