// The last second or so of loudness, for the waveform. Levels arrive from
// the audio whenever they like; the display wants one value per tick at a
// steady rate, so the loudest level since the last tick is kept and then
// committed.
import Foundation

struct LevelTrack: Equatable {
    let capacity: Int
    /// Newest first, always `capacity` long, each 0...1.
    private(set) var samples: [Float]
    private var peak: Float = 0
    private var smoothed: Float = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        samples = Array(repeating: 0, count: self.capacity)
    }

    /// A level from the audio. Out-of-range and not-a-number values are made safe here, once.
    mutating func note(_ level: Float) {
        let safe = level.isFinite ? min(1, max(0, level)) : 0
        peak = max(peak, safe)
    }

    /// One display tick: commit the loudest level since the last one.
    mutating func tick() {
        // Rise at once, fall gradually: a bar that drops to nothing between syllables reads as flicker.
        smoothed = peak >= smoothed ? peak : smoothed * 0.72 + peak * 0.28
        if smoothed < 0.004 { smoothed = 0 }
        peak = 0
        samples.removeLast()
        samples.insert(smoothed, at: 0)
    }

    var latest: Float { samples[0] }

    mutating func clear() {
        samples = Array(repeating: 0, count: capacity)
        peak = 0
        smoothed = 0
    }
}

/// Microphone and speaker tracks side by side. A class so the views can read
/// it every frame without the whole interface being rebuilt for each level.
final class LevelHistory {
    static let capacity = 64
    /// Ticks per second: how fast the waveform travels.
    static let rate: Double = 30

    private(set) var mic = LevelTrack(capacity: capacity)
    private(set) var speaker = LevelTrack(capacity: capacity)

    func note(mic micLevel: Float, speaker speakerLevel: Float) {
        mic.note(micLevel)
        speaker.note(speakerLevel)
    }

    func tick() {
        mic.tick()
        speaker.tick()
    }

    func clear() {
        mic.clear()
        speaker.clear()
    }

    /// A fixed history for pictures and tests: the same speech-like shape every time.
    static func sample(seed: Int = 0, gain: Float = 1) -> LevelHistory {
        let history = LevelHistory()
        for index in 0..<capacity {
            let t = Double(index + seed * 7)
            let syllable = abs(sin(t * 0.33)) * abs(sin(t * 0.071 + 1.3))
            let grain = 0.5 + 0.5 * sin(t * 1.9)
            let level = gain * Float(min(1, 0.08 + 0.92 * syllable * (0.55 + 0.45 * grain)))
            history.note(mic: level, speaker: level)
            history.tick()
        }
        return history
    }
}
