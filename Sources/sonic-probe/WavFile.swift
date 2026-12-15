import Foundation

/// PCM16 mono 24 kHz in a WAV file: what the voice stream takes and gives.
enum WavFile {
    static let rate = 24_000

    struct Unreadable: Error, CustomStringConvertible {
        let description: String
    }

    /// The samples of a WAV file, as PCM16 little-endian bytes.
    static func read(_ path: String) throws -> Data {
        guard let file = FileManager.default.contents(atPath: path) else { throw Unreadable(description: "cannot read \(path)") }
        let bytes = [UInt8](file)
        func word(_ at: Int, _ size: Int) -> Int {
            guard at + size <= bytes.count else { return 0 }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        func tag(_ at: Int) -> String { at + 4 <= bytes.count ? String(decoding: bytes[at..<at + 4], as: UTF8.self) : "" }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else { throw Unreadable(description: "\(path) is not a WAV file") }
        var position = 12
        var format: (tag: Int, channels: Int, rate: Int, bits: Int)?
        while position + 8 <= bytes.count {
            let (name, size) = (tag(position), word(position + 4, 4))
            let body = position + 8
            if name == "fmt " {
                format = (word(body, 2), word(body + 2, 2), word(body + 4, 4), word(body + 14, 2))
            } else if name == "data" {
                guard let format, format.tag == 1, format.channels == 1, format.rate == rate, format.bits == 16 else {
                    throw Unreadable(
                        description: "\(path) must be 16-bit mono at 24 kHz. Convert it: afconvert -f WAVE -d LEI16@24000 -c 1 in.aiff out.wav")
                }
                return Data(bytes[body..<min(body + size, bytes.count)])
            }
            position = body + size + (size % 2)  // chunks are padded to an even length
        }
        throw Unreadable(description: "\(path) has no audio in it")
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
