// Videos the tests make for themselves, built so that the content tells the
// time. Every frame carries its own number as ten black or white bars, and the
// sound is a tone whose pitch steps up each second. A test can then read a
// result back and say which frame of the source, and which second of its
// sound, is at any moment of it.
import AVFoundation
import CoreVideo
import Foundation

struct TestVideo {
    static let framesPerSecond = 30
    /// Bars across the top half of the picture: bit 0 of the frame's number on the left.
    static let bars = 10

    var seconds = 8
    var width = 320
    var height = 180
    var sound = true
    /// The first second that has sound, and the second it stops at when that is not the picture's end.
    var soundFrom = 0
    var soundUntil: Int?
    /// Stored on its side, with a note to players to turn it a quarter clockwise, as a phone does.
    var turned = false
    /// The bottom of the picture is squares of grey that all change every frame, so it takes
    /// real bits to encode, and takes fewer only by getting rougher.
    var noisy = false

    /// The pitch of the tone in each second of the source.
    static func pitch(ofSecond second: Int) -> Double { 300 + 100 * Double(second) }

    func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let pictureIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * (noisy ? 40 : 20),
                AVVideoMaxKeyFrameIntervalKey: Self.framesPerSecond,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ])
        if turned { pictureIn.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0) }
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictureIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(pictureIn)
        var soundIn: AVAssetWriterInput?
        if sound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Tone.rate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            writer.add(input)
            soundIn = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let frame = Counter(), second = Counter(soundFrom)
        var jobs: [(input: AVAssetWriterInput, next: () -> Bool)] = [(pictureIn, {
            guard frame.value < seconds * Self.framesPerSecond, let pool = frames.pixelBufferPool else { return false }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { return false }
            draw(frame.value, into: buffer)
            let time = CMTime(value: CMTimeValue(frame.value), timescale: CMTimeScale(Self.framesPerSecond))
            frame.value += 1
            return frames.append(buffer, withPresentationTime: time)
        })]
        if let soundIn {
            jobs.append((soundIn, {
                guard second.value < soundUntil ?? seconds, let buffer = Tone.buffer(second: second.value) else { return false }
                second.value += 1
                return soundIn.append(buffer)
            }))
        }
        await Self.feed(jobs)
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(max(seconds, sound ? soundUntil ?? 0 : 0)), timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// The picture, top to bottom: the frame's number in bars over the top half, then a red
    /// patch on the left and a green one on the right, then grey or noise.
    private func draw(_ number: Int, into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)

        var barsRow = [UInt8](repeating: 255, count: width * 4)
        var marksRow = [UInt8](repeating: 255, count: width * 4)
        for x in 0..<width {
            let lit = number >> (x * Self.bars / width) & 1 == 1
            let level: UInt8 = lit ? 255 : 0
            barsRow[x * 4] = level
            barsRow[x * 4 + 1] = level
            barsRow[x * 4 + 2] = level
            // Blue, green, red: red on the left half, green on the right.
            marksRow[x * 4] = 0
            marksRow[x * 4 + 1] = x < width / 2 ? 0 : 255
            marksRow[x * 4 + 2] = x < width / 2 ? 255 : 0
        }
        var bottomRow = [UInt8](repeating: 128, count: width * 4)
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes)
            if y < height / 2 {
                row.copyMemory(from: barsRow, byteCount: width * 4)
            } else if y < height * 7 / 10 {
                row.copyMemory(from: marksRow, byteCount: width * 4)
            } else {
                let down = y - height * 7 / 10
                if noisy, down % Self.square == 0 {
                    for x in 0..<width {
                        let level = Self.noise[(number * 7919 + down / Self.square * 211 + x / Self.square) % Self.noise.count]
                        bottomRow[x * 4] = level
                        bottomRow[x * 4 + 1] = level
                        bottomRow[x * 4 + 2] = level
                    }
                }
                row.copyMemory(from: bottomRow, byteCount: width * 4)
            }
        }
    }

    /// The side of one square of grey, in pixels.
    private static let square = 16

    /// The same noise on every run, so the tests see the same videos.
    private static let noise: [UInt8] = {
        var state: UInt32 = 20_260_101
        return (0..<100_000).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        }
    }()

    /// Hands the writer's inputs their items side by side, as fast as it takes them, until
    /// each `next` says there are no more.
    private static func feed(_ jobs: [(input: AVAssetWriterInput, next: () -> Bool)]) async {
        let queue = DispatchQueue(label: "TestVideo.feed")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let all = DispatchGroup()
            for job in jobs {
                all.enter()
                job.input.requestMediaDataWhenReady(on: queue) {
                    while job.input.isReadyForMoreMediaData {
                        if !job.next() {
                            job.input.markAsFinished()
                            return all.leave()
                        }
                    }
                }
            }
            all.notify(queue: queue) { done.resume() }
        }
    }
}

/// A number that a feeding block counts up. Used on one queue only.
private final class Counter: @unchecked Sendable {
    var value: Int
    init(_ value: Int = 0) { self.value = value }
}

/// One second of a steady tone, the same on both channels.
enum Tone {
    static let rate = 44_100

    static func buffer(second: Int) -> CMSampleBuffer? {
        let pitch = TestVideo.pitch(ofSecond: second)
        var samples = [Int16](repeating: 0, count: rate * 2)
        for i in 0..<rate {
            let level = Int16(9000 * sin(2 * Double.pi * pitch * Double(i) / Double(rate)))
            samples[i * 2] = level
            samples[i * 2 + 1] = level
        }
        var basic = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &basic, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let bytes = samples.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let format, let block else { return nil }
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: rate,
            presentationTimeStamp: CMTime(value: CMTimeValue(second), timescale: 1), packetDescriptions: nil, sampleBufferOut: &buffer)
        return buffer
    }
}

/// A folder for one test's files, removed when the test is over.
func withScratch<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonicVideoTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}
