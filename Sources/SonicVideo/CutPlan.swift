// Which stretches of a video a cut keeps, and the video they make when put
// end to end. The stretches are in whole frames, so each one starts on a frame
// of the new file and the picture and the sound stay in step.
import AVFoundation
import Foundation
import SuperSonicTypes

enum CutPlan {
    /// One stretch to keep: where it starts in the source, and how many frames it runs.
    struct Piece: Equatable {
        let start: Double
        let frames: Int
    }

    /// The stretches end to end, ready to be read as one video.
    struct Joined {
        let asset: AVAsset
        let picture: AVAssetTrack
        let sound: [AVAssetTrack]
        let length: CMTime
    }

    /// The stretches that are left once each is held inside `span`, the part of the video
    /// that has a picture, and trimmed to whole frames, in the order given. `frame` is how
    /// long one frame lasts.
    static func pieces(_ asked: [VideoRange], within span: ClosedRange<Double>, frame: Double) -> [Piece] {
        asked.compactMap { range in
            guard !range.start.isNaN, !range.end.isNaN else { return nil }
            let start = max(span.lowerBound, range.start), end = min(span.upperBound, range.end)
            guard end > start else { return nil }
            // A hundredth of a frame of slack, so 2 seconds at 30 frames a second is 60 frames and not 59.
            let frames = Int((end - start) / frame + 0.01)
            return frames > 0 ? Piece(start: start, frames: frames) : nil
        }
    }

    /// The bits a second a cut gets: enough to look like the source. Up to twice what the
    /// source has, because encoding again loses a little, and no more than a picture this size can use.
    static func bits(for size: PictureSize, framesPerSecond: Double, source: Double) -> Int {
        let useful = Double(size.pixels) * min(framesPerSecond, 30) * 0.1
        let wanted = source > 0 ? min(useful, max(2 * source, 1_000_000)) : useful
        return Int(max(wanted, 100_000))
    }

    static func join(_ pieces: [Piece], of source: VideoSource) throws -> Joined {
        let whole = AVMutableComposition()
        guard let picture = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoError.failed("put the stretches together", nil)
        }
        let sound = source.sound.compactMap { from in
            whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid).map { (from, $0) }
        }
        var at = CMTime.zero
        do {
            for piece in pieces {
                let range = CMTimeRange(start: CMTime(seconds: piece.start, preferredTimescale: 90_000),
                                        duration: CMTimeMultiply(source.frameTime, multiplier: Int32(piece.frames)))
                try place(range, of: source.picture, covering: source.pictureSpan, in: picture, at: at)
                for (from, into) in sound { try place(range, of: from.track, covering: from.span, in: into, at: at) }
                at = at + range.duration
            }
        } catch {
            throw VideoError.failed("put the stretches together", error)
        }
        // A sound track that covers none of the stretches is left out.
        let heard = sound.map(\.1).filter { !$0.segments.isEmpty }
        for (_, track) in sound where track.segments.isEmpty { whole.removeTrack(track) }
        return Joined(asset: whole, picture: picture, sound: heard, length: at)
    }

    /// Put the part of `range` that `track` has at its own place after `at`. A track that
    /// starts late or ends early leaves a gap, so what follows is not pulled forward.
    private static func place(_ range: CMTimeRange, of track: AVAssetTrack, covering span: CMTimeRange,
                              in into: AVMutableCompositionTrack, at: CMTime) throws {
        guard let (part, after) = part(of: range, in: span) else { return }
        try into.insertTimeRange(part, of: track, at: at + after)
    }

    /// The part of `range` that a track covering `span` has, and how far into the range that
    /// part starts. Nil when the track has none of it.
    static func part(of range: CMTimeRange, in span: CMTimeRange) -> (part: CMTimeRange, after: CMTime)? {
        let part = range.intersection(span)
        guard part.duration > .zero else { return nil }
        return (part, part.start - range.start)
    }
}
