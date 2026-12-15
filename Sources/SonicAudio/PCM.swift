// The one audio format the voice model hears and speaks, and the way in and
// out of it: PCM16 little-endian, mono, 24 kHz.
//
// The converter and the chunker are adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/Audio.swift. See THIRD-PARTY-NOTICES.md.
import AVFoundation
import Foundation

enum PCM {
    static let rate = 24_000.0
    /// What goes over the wire.
    static let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
    /// The same sound as the player node takes it.
    static let playable = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!

    static func data(_ samples: [Int16]) -> Data {
        var d = Data(capacity: samples.count * 2)
        for s in samples {
            let u = UInt16(bitPattern: s)
            d.append(UInt8(u & 0xFF))
            d.append(UInt8(u >> 8))
        }
        return d
    }

    static func samples(_ data: Data) -> [Int16] {
        data.withUnsafeBytes { raw in
            (0..<data.count / 2).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }

    /// A buffer the player takes; nil for nothing to play. An odd last byte is not a sample.
    static func buffer(_ data: Data) -> AVAudioPCMBuffer? {
        let n = data.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: playable, frameCapacity: AVAudioFrameCount(n)),
              let out = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = AVAudioFrameCount(n)
        data.withUnsafeBytes { raw in
            for i in 0..<n {
                out[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        return buf
    }

    /// Loudness for a display: 0 at -50 dBFS and below, 1 at full scale.
    static func level(rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 50))
    }

    static func level(_ samples: [Int16]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples {
            let f = Float(s) / 32768
            sum += f * f
        }
        return level(rms: (sum / Float(samples.count)).squareRoot())
    }
}

/// Whatever the input delivers -> 24 kHz mono 16-bit samples.
final class InputConverter {
    private let converter: AVAudioConverter
    private let ratio: Double

    init?(from input: AVAudioFormat) {
        guard let c = AVAudioConverter(from: input, to: PCM.wire) else { return nil }
        // Voice processing hands the one processed voice over on several channels: the first is all of it.
        if input.channelCount > 2 { c.channelMap = [0] }
        converter = c
        ratio = PCM.rate / input.sampleRate
    }

    /// One tap buffer in, its samples out. A resampler keeps a few milliseconds back for the next buffer.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: PCM.wire, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let p = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

/// Collects samples and hands them on in pieces of one fixed length (40 ms).
struct Chunker {
    static let milliseconds = 40
    let samplesPerChunk = Int(PCM.rate) * Chunker.milliseconds / 1000
    private var pending: [Int16] = []

    mutating func push(_ samples: [Int16]) -> [[Int16]] {
        pending += samples
        var out: [[Int16]] = []
        while pending.count >= samplesPerChunk {
            out.append(Array(pending.prefix(samplesPerChunk)))
            pending.removeFirst(samplesPerChunk)
        }
        return out
    }

    mutating func reset() { pending.removeAll() }
}

/// Levels for the display at a steady pace. The taps deliver sound in bursts
/// (about a tenth of a second at a time), which would make a meter jump ten
/// times a second; here every 40 ms slice waits its turn and one pair goes out
/// per tick.
struct LevelMeter {
    static let interval = 0.04
    private var mic: [Float] = []
    private var speaker: [Float] = []
    private var last: (mic: Float, speaker: Float) = (0, 0)

    mutating func heard(_ level: Float) { mic.append(level) }
    mutating func rendered(_ levels: [Float]) { speaker += levels }

    /// The pair for this tick. A side that has nothing new falls away instead of freezing.
    mutating func next() -> (mic: Float, speaker: Float) {
        last = (Self.take(&mic, last.mic), Self.take(&speaker, last.speaker))
        return last
    }

    mutating func reset() {
        mic.removeAll()
        speaker.removeAll()
        last = (0, 0)
    }

    private static func take(_ waiting: inout [Float], _ last: Float) -> Float {
        // More than a fifth of a second behind: the display would lag what is heard. Skip ahead.
        if waiting.count > 5 { waiting.removeFirst(waiting.count - 3) }
        guard !waiting.isEmpty else { return last < 0.02 ? 0 : last / 2 }
        return waiting.removeFirst()
    }
}
