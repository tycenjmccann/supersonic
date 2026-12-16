// One pass from a video to a new mp4. AVFoundation decodes the frames, turns
// them the right way up, scales them and puts them on an even beat; the Mac's
// hardware encoder writes them as H.264; the sound is mixed into one AAC track.
import AVFoundation
import CoreGraphics
import Foundation
import SuperSonicTypes
import VideoToolbox

/// The size of a picture in pixels.
struct PictureSize: Equatable {
    let width: Int
    let height: Int

    var pixels: Int { width * height }

    /// The hardware H.264 encoder takes nothing bigger than 4096 by 2304.
    static let mostPixels = 4096 * 2304
    static let longestSide = 4096.0

    /// `shown`, made small enough for the encoder and, when asked, for its short side to
    /// be at most `shortSide`. Never enlarged. Even numbers, as H.264 wants.
    static func fitting(_ shown: CGSize, shortSide: Int? = nil) -> PictureSize {
        let width = Double(shown.width), height = Double(shown.height)
        var scale = min(1, longestSide / max(width, height), (Double(mostPixels) / (width * height)).squareRoot())
        if let shortSide { scale = min(scale, Double(shortSide) / min(width, height)) }
        return PictureSize(width: even(width * scale), height: even(height * scale))
    }

    private static func even(_ length: Double) -> Int { max(2, Int((length + 0.01) / 2) * 2) }
}

/// The sound of the new file.
struct SoundFormat: Equatable {
    let rate: Double
    let channels: Int
    let bits: Int
}

/// Everything one pass needs to know.
struct Pass {
    let asset: AVAsset
    let picture: AVAssetTrack
    let sound: [AVAssetTrack]
    let length: CMTime
    /// Moves the stored picture to the shown one, and how big the shown one is.
    let upright: CGAffineTransform
    let shownSize: CGSize
    /// The picture of the new file: its size, how long each frame stays up, its bits a second.
    let size: PictureSize
    let frameTime: CMTime
    let pictureBits: Int
    /// Seconds between frames that stand on their own. Fewer of them leave more bits for the rest.
    let keyFrameEvery: Double
    /// Nil writes no sound.
    let soundFormat: SoundFormat?
}

enum Transcode {
    /// Write `pass` to `output`, which must not exist. A file that is not finished is removed.
    static func run(_ pass: Pass, to output: URL) async throws {
        let work: Work
        do {
            work = try Work(pass, output: output)
        } catch let error as VideoError {
            throw error
        } catch {
            throw VideoError.failed("write '\(output.lastPathComponent)'", error)
        }
        do {
            try await work.run()
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}

/// The reader, the writer and what runs between them, for one pass.
private final class Work: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let pumps: [Pump]
    private let length: CMTime
    private let name: String

    init(_ pass: Pass, output: URL) throws {
        name = output.lastPathComponent
        length = pass.length
        reader = try AVAssetReader(asset: pass.asset)
        writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        // The index goes at the front, so the file can be read as it arrives.
        writer.shouldOptimizeForNetworkUse = true
        var pumps: [Pump] = []

        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [pass.picture], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        frames.videoComposition = Self.layout(pass)
        frames.alwaysCopiesSampleData = false
        let pictureSettings = Self.pictureSettings(pass)
        guard reader.canAdd(frames), writer.canApply(outputSettings: pictureSettings, forMediaType: .video) else {
            throw VideoError("Could not write '\(name)': the picture is a size or kind this Mac cannot encode")
        }
        reader.add(frames)
        let pictureIn = AVAssetWriterInput(mediaType: .video, outputSettings: pictureSettings)
        pictureIn.expectsMediaDataInRealTime = false
        writer.add(pictureIn)
        pumps.append(Pump(from: frames, into: pictureIn, writer: writer, label: "picture"))

        if let format = pass.soundFormat, !pass.sound.isEmpty {
            // Every sound track (a recording has the Mac's sound and the microphone apart) in one.
            let mix = AVAssetReaderAudioMixOutput(audioTracks: pass.sound, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.rate,
                AVNumberOfChannelsKey: format.channels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            mix.alwaysCopiesSampleData = false
            let soundSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.rate,
                AVNumberOfChannelsKey: format.channels,
                AVEncoderBitRateKey: format.bits,
            ]
            guard reader.canAdd(mix), writer.canApply(outputSettings: soundSettings, forMediaType: .audio) else {
                throw VideoError("Could not write '\(name)': its sound is a kind this Mac cannot encode")
            }
            reader.add(mix)
            let soundIn = AVAssetWriterInput(mediaType: .audio, outputSettings: soundSettings)
            soundIn.expectsMediaDataInRealTime = false
            writer.add(soundIn)
            pumps.append(Pump(from: mix, into: soundIn, writer: writer, label: "sound"))
        }
        self.pumps = pumps
    }

    func run() async throws {
        try Task.checkCancellation()
        guard reader.startReading() else { throw VideoError.failed("read the video", reader.error) }
        guard writer.startWriting() else { throw VideoError.failed("write '\(name)'", writer.error) }
        writer.startSession(atSourceTime: .zero)

        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for pump in pumps {
                    group.addTask {
                        await pump.run()
                        // One side that stops early must not leave the other waiting for ever.
                        if self.broken { self.pumps.forEach { $0.stop() } }
                    }
                }
            }
        } onCancel: {
            reader.cancelReading()
            pumps.forEach { $0.stop() }
        }

        if Task.isCancelled {
            writer.cancelWriting()
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw VideoError.failed("read the video", reader.error)
        }
        guard writer.status == .writing else { throw VideoError.failed("write '\(name)'", writer.error) }
        // The last frame stays up until the end, so the new file is as long as it was asked to be.
        writer.endSession(atSourceTime: length)
        await writer.finishWriting()
        guard writer.status == .completed else { throw VideoError.failed("write '\(name)'", writer.error) }
    }

    private var broken: Bool {
        reader.status == .failed || reader.status == .cancelled || writer.status != .writing
    }

    /// Where each frame goes: turned upright, scaled to the new size, one every `frameTime`.
    private static func layout(_ pass: Pass) -> AVVideoComposition {
        let layout = AVMutableVideoComposition()
        layout.renderSize = CGSize(width: pass.size.width, height: pass.size.height)
        layout.frameDuration = pass.frameTime
        // Plain HD colour, whatever the source was.
        layout.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        layout.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        layout.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let scale = CGAffineTransform(scaleX: CGFloat(pass.size.width) / pass.shownSize.width,
                                      y: CGFloat(pass.size.height) / pass.shownSize.height)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: pass.picture)
        layer.setTransform(pass.upright.concatenating(scale), at: .zero)
        let whole = AVMutableVideoCompositionInstruction()
        whole.timeRange = CMTimeRange(start: .zero, duration: pass.length)
        whole.layerInstructions = [layer]
        layout.instructions = [whole]
        return layout
    }

    private static func pictureSettings(_ pass: Pass) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pass.size.width,
            AVVideoHeightKey: pass.size.height,
            // The hardware encoder wherever it can take the size; it is many times faster.
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: pass.pictureBits,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalDurationKey: pass.keyFrameEvery,
                AVVideoExpectedSourceFrameRateKey: max(1, Int((1 / pass.frameTime.seconds).rounded())),
            ],
        ]
    }
}

/// Moves one track's samples from the reader to the writer, as fast as the writer takes them.
private final class Pump: @unchecked Sendable {
    private let from: AVAssetReaderOutput
    private let into: AVAssetWriterInput
    private let writer: AVAssetWriter
    private let queue: DispatchQueue
    // Both touched only on `queue`.
    private var ended: CheckedContinuation<Void, Never>?
    private var over = false

    init(from: AVAssetReaderOutput, into: AVAssetWriterInput, writer: AVAssetWriter, label: String) {
        self.from = from
        self.into = into
        self.writer = writer
        queue = DispatchQueue(label: "SonicVideo.\(label)")
    }

    /// Returns when the track has no more samples, or when it was stopped.
    func run() async {
        await withCheckedContinuation { ended in
            queue.async {
                if self.over { return ended.resume() }
                self.ended = ended
                self.into.requestMediaDataWhenReady(on: self.queue) {
                    while !self.over, self.into.isReadyForMoreMediaData {
                        guard let next = self.from.copyNextSampleBuffer(), self.into.append(next) else { return self.end() }
                    }
                }
            }
        }
    }

    func stop() {
        queue.async { self.end() }
    }

    private func end() {
        if over { return }
        over = true
        if writer.status == .writing { into.markAsFinished() }
        ended?.resume()
        ended = nil
    }
}
