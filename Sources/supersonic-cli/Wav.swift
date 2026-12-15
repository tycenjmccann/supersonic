// PCM16 mono 24 kHz in a WAV file: what the voice stream takes and gives.
import Foundation

enum Wav {
    static let rate = 24_000

    struct Unreadable: Error, CustomStringConvertible {
        let description: String
    }

    /// The samples of a WAV file as PCM16 little-endian mono at 24 kHz.
    /// Other rates and stereo are converted, so a clip from `say` needs no
    /// care beyond being 16-bit PCM.
    static func read(_ path: String) throws -> Data {
        guard let file = FileManager.default.contents(atPath: path) else { throw Unreadable(description: "Cannot read \(path).") }
        let bytes = [UInt8](file)
        func word(_ at: Int, _ size: Int) -> Int {
            guard at + size <= bytes.count else { return 0 }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        func tag(_ at: Int) -> String { at + 4 <= bytes.count ? String(decoding: bytes[at..<at + 4], as: UTF8.self) : "" }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else { throw Unreadable(description: "\(path) is not a WAV file.") }
        var position = 12
        var format: (tag: Int, channels: Int, rate: Int, bits: Int)?
        while position + 8 <= bytes.count {
            let (name, size) = (tag(position), word(position + 4, 4))
            let body = position + 8
            if name == "fmt " {
                format = (word(body, 2), word(body + 2, 2), word(body + 4, 4), word(body + 14, 2))
            } else if name == "data" {
                guard let format, format.tag == 1, format.bits == 16, format.channels >= 1, format.rate > 0 else {
                    throw Unreadable(description: "\(path) must be 16-bit PCM. Convert it: afconvert -f WAVE -d LEI16@24000 -c 1 in.aiff out.wav")
                }
                let end = min(body + size, bytes.count)
                var samples: [Int16] = []
                samples.reserveCapacity((end - body) / 2 / format.channels)
                var at = body
                while at + 2 * format.channels <= end {
                    // Channels are averaged into one.
                    var sum = 0
                    for channel in 0..<format.channels { sum += Int(Int16(truncatingIfNeeded: word(at + 2 * channel, 2))) }
                    samples.append(Int16(sum / format.channels))
                    at += 2 * format.channels
                }
                return pcm(resample(samples, from: format.rate, to: rate))
            }
            position = body + size + (size % 2)  // chunks are padded to an even length
        }
        throw Unreadable(description: "\(path) has no audio in it.")
    }

    /// Straight-line resampling: good enough for speech fed to a recogniser.
    static func resample(_ samples: [Int16], from: Int, to: Int) -> [Int16] {
        guard from != to, !samples.isEmpty else { return samples }
        let count = max(1, samples.count * to / from)
        let step = Double(from) / Double(to)
        return (0..<count).map { index in
            let position = Double(index) * step
            let low = min(Int(position), samples.count - 1), high = min(low + 1, samples.count - 1)
            let part = position - Double(low)
            return Int16(Double(samples[low]) * (1 - part) + Double(samples[high]) * part)
        }
    }

    static func pcm(_ samples: [Int16]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples { withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    static func write(_ pcm: Data, to path: String) throws {
        var file = Data()
        func append<Number: FixedWidthInteger>(_ value: Number) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        file.append(Data("RIFF".utf8))
        append(UInt32(36 + pcm.count))
        file.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(UInt32(rate))
        append(UInt32(rate * 2))  // bytes a second
        append(UInt16(2))  // bytes a sample
        append(UInt16(16))  // bits a sample
        file.append(Data("data".utf8))
        append(UInt32(pcm.count))
        file.append(pcm)
        try file.write(to: URL(fileURLWithPath: path))
    }
}
