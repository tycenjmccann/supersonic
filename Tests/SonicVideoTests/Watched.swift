// Reading a video back, to check what it holds and not just how long it is:
// every frame with its time and the number its bars spell, and the sound as
// samples, so a test can ask which second's tone plays at any moment.
import AVFoundation
import CoreGraphics
import Foundation
import Testing

/// What one frame of a test video shows.
struct Seen: Equatable {
    /// The number the bars spell: which frame of the source this is.
    let number: Int
    /// Whether the red patch and the green patch are where they were drawn.
    let marksInPlace: Bool
}

extension Seen {
    /// Read from BGRA pixels. `turned` is for a picture shown a quarter turn clockwise from
    /// how it was drawn: what was drawn at (u, v) is then shown at (1 - v, u).
    init(pixels: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int, turned: Bool) {
        func colour(_ u: Double, _ v: Double) -> (red: Int, green: Int, blue: Int) {
            let (x, y) = turned ? (1 - v, u) : (u, v)
            let column = min(width - 1, Int(x * Double(width))), row = min(height - 1, Int(y * Double(height)))
            let pixel = pixels.advanced(by: row * rowBytes + column * 4).assumingMemoryBound(to: UInt8.self)
            return (Int(pixel[2]), Int(pixel[1]), Int(pixel[0]))
        }
        var number = 0
        for bar in 0..<TestVideo.bars {
            let c = colour((Double(bar) + 0.5) / Double(TestVideo.bars), 0.25)
            if c.red + c.green + c.blue > 384 { number |= 1 << bar }
        }
        let red = colour(0.25, 0.6), green = colour(0.75, 0.6)
        self.init(number: number, marksInPlace: red.red > 150 && red.green < 100 && green.green > 150 && green.red < 100)
    }
}

/// Everything a test wants to know about a video file.
struct Watched {
    struct Frame {
        let time: Double
        let seen: Seen
    }

    var seconds = 0.0
    var bytes = 0
    var width = 0
    var height = 0
    /// The turn the file asks players to make. A file we write asks for none.
    var turn = CGAffineTransform.identity
    /// "avc1" is H.264, "aac " is AAC.
    var pictureKind = ""
    var soundKind: String?
    var soundChannels = 0
    var soundRate = 0.0
    var frames: [Frame] = []
    /// The sound, mixed to one channel, from the start of the file.
    var samples: [Int16] = []

    init(_ url: URL, turned: Bool = false) async throws {
        let asset = AVURLAsset(url: url)
        seconds = try await asset.load(.duration).seconds
        bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let reader = try AVAssetReader(asset: asset)

        let picture = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (size, turn, formats) = try await picture.load(.naturalSize, .preferredTransform, .formatDescriptions)
        (width, height, self.turn) = (Int(size.width), Int(size.height), turn)
        pictureKind = formats.first.map { Self.fourLetters($0.mediaSubType.rawValue) } ?? ""
        let pictureOut = AVAssetReaderTrackOutput(track: picture, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(pictureOut)

        var soundOut: AVAssetReaderTrackOutput?
        if let sound = try await asset.loadTracks(withMediaType: .audio).first {
            let formats = try await sound.load(.formatDescriptions)
            if let format = formats.first, let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                soundKind = Self.fourLetters(format.mediaSubType.rawValue)
                soundChannels = Int(basic.mChannelsPerFrame)
                soundRate = basic.mSampleRate
            }
            let output = AVAssetReaderTrackOutput(track: sound, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            soundOut = output
        }
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        while let buffer = pictureOut.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(buffer) else { continue }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(image) else { continue }
            let seen = Seen(pixels: base, width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image),
                            rowBytes: CVPixelBufferGetBytesPerRow(image), turned: turned)
            frames.append(Frame(time: CMSampleBufferGetPresentationTimeStamp(buffer).seconds, seen: seen))
        }
        frames.sort { $0.time < $1.time }

        while let buffer = soundOut?.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            // Each buffer goes where its own time says, so a gap in the file is a gap here.
            let first = Int((CMSampleBufferGetPresentationTimeStamp(buffer).seconds * soundRate).rounded())
            var part = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 2, destination: &part)
            if first > samples.count { samples += [Int16](repeating: 0, count: first - samples.count) }
            samples += part
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }

    /// The frame on screen at `time`.
    func frame(at time: Double) -> Frame? {
        frames.last { $0.time <= time + 0.0001 }
    }

    /// Frames a second, from how far apart the frames are.
    var framesPerSecond: Double {
        guard frames.count > 1, let first = frames.first, let last = frames.last else { return 0 }
        return Double(frames.count - 1) / (last.time - first.time)
    }

    /// Which second of the source's sound plays over the 40 ms from `time`: the pitch,
    /// counted from how often the wave crosses zero. Nil when it is silent there.
    func tone(at time: Double) -> Int? {
        let from = Int(time * soundRate), count = Int(0.04 * soundRate)
        guard from >= 0, from + count <= samples.count else { return nil }
        var crossings = 0
        var above = false, started = false
        for sample in samples[from..<from + count] where abs(Int(sample)) > 600 {
            if started, above != (sample > 0) { crossings += 1 }
            above = sample > 0
            started = true
        }
        guard started else { return nil }
        let pitch = Double(crossings) / 2 / 0.04
        return Int(((pitch - TestVideo.pitch(ofSecond: 0)) / 100).rounded())
    }

    /// The frame a player shows at `time`, with the file's own turn applied, read the same way.
    static func shown(in url: URL, at time: Double, turned: Bool) async throws -> Seen {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Seen(pixels: try #require(context.data), width: image.width, height: image.height,
                    rowBytes: context.bytesPerRow, turned: turned)
    }

    private static func fourLetters(_ code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8(code >> $0 & 0xFF) }, encoding: .ascii) ?? ""
    }
}
