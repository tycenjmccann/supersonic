// Cutting and shrinking video files with AVFoundation. See VideoContracts.swift.
//
// Both jobs decode the video and encode it again with the Mac's hardware H.264
// encoder. A cut then lands on the time asked for and not on the nearest key
// frame, and a small copy can have any picture size and frame rate.
import AVFoundation
import Foundation
import SuperSonicTypes

public struct VideoEditor: VideoEditing {
    /// How far under the byte limit the first try at a small copy aims. Tests aim over it
    /// on purpose, to see the second try.
    let aim: Double

    public init() { self.init(aim: ShrinkPlan.usualAim) }

    init(aim: Double) { self.aim = aim }

    public func seconds(of video: URL) async throws -> Double {
        try await VideoSource.open(video).seconds
    }

    public func cut(_ video: URL, keeping ranges: [VideoRange], to output: URL) async throws -> VideoFile {
        let source = try await VideoSource.open(video)
        try Self.leaveAlone(output)
        guard !ranges.isEmpty else { throw VideoError.nothingAsked }
        // Held to where the video has a picture. Sound often runs on a little past it, and a
        // stretch "to the end" would otherwise end in black frames.
        let span = source.pictureSpan.start.seconds...source.pictureSpan.end.seconds
        let pieces = CutPlan.pieces(ranges, within: span, frame: source.frameTime.seconds)
        guard !pieces.isEmpty else { throw VideoError.nothingLeft(seconds: source.seconds) }

        let joined = try CutPlan.join(pieces, of: source)
        let size = PictureSize.fitting(source.shownSize)
        let sound = SoundFormat(rate: source.soundRate >= 48_000 ? 48_000 : 44_100,
                                channels: min(2, source.soundChannels),
                                bits: source.soundChannels > 1 ? 128_000 : 64_000)
        try await Transcode.run(Pass(
            asset: joined.asset, picture: joined.picture, sound: joined.sound, length: joined.length,
            upright: source.upright, shownSize: source.shownSize,
            size: size, frameTime: source.frameTime,
            pictureBits: CutPlan.bits(for: size, framesPerSecond: source.framesPerSecond, source: source.pictureBits),
            keyFrameEvery: 2, soundFormat: sound
        ), to: output)
        return try await Self.written(output)
    }

    public func shrink(_ video: URL, under byteLimit: Int, to output: URL) async throws -> VideoFile {
        let source = try await VideoSource.open(video)
        try Self.leaveAlone(output)
        let facts = ShrinkPlan.Video(seconds: source.seconds, shown: source.shownSize,
                                     framesPerSecond: source.framesPerSecond, hasSound: !source.sound.isEmpty)
        var plan = try ShrinkPlan.first(for: facts, byteLimit: byteLimit, aim: aim)
        while true {
            try await Transcode.run(Pass(
                asset: source.asset, picture: source.picture, sound: source.sound.map(\.track), length: source.length,
                upright: source.upright, shownSize: source.shownSize,
                size: plan.size, frameTime: CMTime(seconds: 1 / plan.framesPerSecond, preferredTimescale: 60_000),
                pictureBits: plan.pictureBits, keyFrameEvery: plan.keyFrameEvery, soundFormat: plan.sound
            ), to: output)
            // The encoder aims at a size and can miss it. Only the bytes on disk count.
            let bytes = Self.bytes(of: output)
            if bytes <= byteLimit { break }
            try? FileManager.default.removeItem(at: output)
            plan = try plan.next(for: facts, byteLimit: byteLimit, wrote: bytes)
        }
        return try await Self.written(output)
    }

    /// Nothing here writes over a file, the source least of all.
    private static func leaveAlone(_ output: URL) throws {
        if FileManager.default.fileExists(atPath: output.path) { throw VideoError.exists(output.lastPathComponent) }
        try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    private static func bytes(of file: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// The new file and how long it really runs.
    private static func written(_ output: URL) async throws -> VideoFile {
        do {
            return VideoFile(url: output, seconds: try await AVURLAsset(url: output).load(.duration).seconds)
        } catch {
            throw VideoError.failed("read back '\(output.lastPathComponent)'", error)
        }
    }
}
