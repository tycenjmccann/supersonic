// A microphone and speaker made of files, so a whole session runs with no
// sound: speech comes from a WAV file at the pace a person talks, with
// silence between clips as a real microphone gives, and the reply is
// collected and written to a WAV file.
import Foundation
import SuperSonicTypes

final class FileAudio: AudioIO, @unchecked Sendable {
    /// 32 ms of PCM16 mono at 24 kHz.
    private static let chunk = Wav.rate * 32 / 1000 * 2

    private let lock = NSLock()
    private var input: (@Sendable (Data) -> Void)?
    private var level: (@Sendable (Float, Float) -> Void)?
    private var clip = Data()
    private var position = 0
    private var reply = Data()
    private var playsUntil = Date.distantPast
    private var flushes = 0
    private var feeder: Task<Void, Never>?
    private let replyPath: String?

    init(replyPath: String?) { self.replyPath = replyPath }

    var onInput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { input } }
        set { lock.withLock { input = newValue } }
    }
    var onLevel: (@Sendable (Float, Float) -> Void)? {
        get { lock.withLock { level } }
        set { lock.withLock { level = newValue } }
    }

    /// Seconds of reply collected, and how often the speaker was emptied.
    var replySeconds: Double { lock.withLock { Double(reply.count) / 2 / Double(Wav.rate) } }
    var flushCount: Int { lock.withLock { flushes } }
    /// True while a clip is still being spoken.
    var isSpeaking: Bool { lock.withLock { position < clip.count } }

    /// Say this clip into the microphone, starting now.
    func speak(_ pcm: Data) {
        lock.withLock {
            clip = pcm
            position = 0
        }
    }

    func start() throws {
        let feeder = Task.detached(priority: .userInitiated) { [weak self] in
            let clock = ContinuousClock()
            var next = clock.now
            while !Task.isCancelled {
                guard let self else { return }
                let (frame, handler, meter) = self.lock.withLock { () -> (Data, (@Sendable (Data) -> Void)?, (@Sendable (Float, Float) -> Void)?) in
                    var frame = Data(count: Self.chunk)  // silence, as a quiet room gives
                    if self.position < self.clip.count {
                        let end = min(self.position + Self.chunk, self.clip.count)
                        frame.replaceSubrange(0..<(end - self.position), with: self.clip[self.position..<end])
                        self.position = end
                    }
                    return (frame, self.input, self.level)
                }
                handler?(frame)
                meter?(Self.loudness(frame), self.isPlaying ? 0.5 : 0)
                next += .milliseconds(32)
                try? await clock.sleep(until: next)
            }
        }
        lock.withLock { self.feeder = feeder }
    }

    func play(_ pcm: Data) {
        lock.withLock {
            reply.append(pcm)
            // As a speaker would: each chunk plays after the one before it.
            let now = Date()
            playsUntil = max(playsUntil, now).addingTimeInterval(Double(pcm.count) / 2 / Double(Wav.rate))
        }
    }

    func flush() {
        lock.withLock {
            playsUntil = Date()
            flushes += 1
        }
    }

    var isPlaying: Bool { lock.withLock { Date() < playsUntil } }

    func stop() {
        let (feeder, reply) = lock.withLock { (self.feeder, self.reply) }
        feeder?.cancel()
        if let replyPath, !reply.isEmpty { try? Wav.write(reply, to: replyPath) }
    }

    /// 0 to 1, from the root mean square of the samples.
    private static func loudness(_ frame: Data) -> Float {
        var sum = 0.0
        var count = 0.0
        frame.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for sample in raw.bindMemory(to: Int16.self) {
                let value = Double(Int16(littleEndian: sample)) / 32768
                sum += value * value
                count += 1
            }
        }
        return count == 0 ? 0 : Float(min(1, (sum / count).squareRoot() * 4))
    }
}
