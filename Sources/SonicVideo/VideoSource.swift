// What a video file is, read once before any work: how long it runs, how big
// its picture is when shown the right way up, how fast its frames come and
// what sound it has.
import AVFoundation
import CoreGraphics
import Foundation
import SuperSonicTypes

struct VideoSource {
    /// One sound track and the stretch of the video it covers.
    struct Sound {
        let track: AVAssetTrack
        let span: CMTimeRange
    }

    let asset: AVURLAsset
    /// The file's name, for messages.
    let name: String
    let length: CMTime
    let picture: AVAssetTrack
    /// The stretch of the video that has a picture.
    let pictureSpan: CMTimeRange
    let sound: [Sound]
    /// The picture as a player shows it: after the turn a phone or a recorder asked for.
    let shownSize: CGSize
    /// Moves the stored picture to the shown one, with its corner at zero.
    let upright: CGAffineTransform
    /// How long one frame stays up when the frames come fastest.
    let frameTime: CMTime
    /// What the picture takes in the file, in bits a second. Zero when the file does not say.
    let pictureBits: Double
    /// The most channels and the highest rate among the sound tracks.
    let soundChannels: Int
    let soundRate: Double

    var seconds: Double { length.seconds }
    var framesPerSecond: Double { 1 / frameTime.seconds }

    /// Frames come no faster than this in a file we write, and no slower in a cut.
    static let fastest = CMTime(value: 1, timescale: 60)
    static let slowest = CMTime(value: 1, timescale: 10)

    static func open(_ url: URL) async throws -> VideoSource {
        let name = url.lastPathComponent
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { throw VideoError.missing(name) }
        guard !isFolder.boolValue else { throw VideoError.notAVideo(name) }

        let asset = AVURLAsset(url: url)
        do {
            let length = try await asset.load(.duration)
            guard let picture = try await asset.loadTracks(withMediaType: .video).first,
                  length.isNumeric, length.seconds > 0 else { throw VideoError.notAVideo(name) }
            let (natural, turn, span) = try await picture.load(.naturalSize, .preferredTransform, .timeRange)
            let (least, nominal, bits) = try await picture.load(.minFrameDuration, .nominalFrameRate, .estimatedDataRate)
            let (upright, shown) = Self.upright(turn, natural: natural)
            guard shown.width >= 1, shown.height >= 1, span.start.isNumeric, span.duration.isNumeric,
                  span.duration > .zero else { throw VideoError.notAVideo(name) }

            var sound: [Sound] = []
            var channels = 1
            var rate = 0.0
            for track in try await asset.loadTracks(withMediaType: .audio) {
                let (span, formats) = try await track.load(.timeRange, .formatDescriptions)
                sound.append(Sound(track: track, span: span))
                for format in formats {
                    guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { continue }
                    channels = max(channels, Int(basic.mChannelsPerFrame))
                    rate = max(rate, basic.mSampleRate)
                }
            }
            return VideoSource(asset: asset, name: name, length: length, picture: picture, pictureSpan: span, sound: sound,
                               shownSize: shown, upright: upright, frameTime: frameTime(least: least, nominal: nominal),
                               pictureBits: Double(bits), soundChannels: channels, soundRate: rate)
        } catch let error as VideoError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // AVFoundation could not make sense of the file at all.
            throw VideoError.notAVideo(name)
        }
    }

    /// The turn a track asks for, with whatever shift puts the turned picture's corner at
    /// zero, and the size of the picture once turned.
    static func upright(_ turn: CGAffineTransform, natural: CGSize) -> (CGAffineTransform, CGSize) {
        let box = CGRect(origin: .zero, size: natural).applying(turn)
        return (turn.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY)), box.size)
    }

    /// A screen recording holds a frame for as long as nothing moves, so its average rate
    /// says little. The shortest frame says how fast it gets.
    static func frameTime(least: CMTime, nominal: Float) -> CMTime {
        var time = CMTime(value: 1, timescale: 30)
        if least.isNumeric, least.seconds > 0 {
            time = least
        } else if nominal > 0 {
            time = CMTime(seconds: 1 / Double(nominal), preferredTimescale: 60_000)
        }
        return min(max(time, fastest), slowest)
    }
}
