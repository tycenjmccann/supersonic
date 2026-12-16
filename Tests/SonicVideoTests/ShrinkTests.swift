import AVFoundation
import Foundation
import SuperSonicTypes
import Testing
@testable import SonicVideo

@Suite struct ShrinkTests {
    let editor = VideoEditor()
    /// Eight seconds whose picture changes all over on every frame, so that it takes the bits
    /// it is given and a copy is only as small as the plan makes it.
    static let busy = TestVideo(width: 640, height: 360, noisy: true)
    static let whole = [VideoRange(start: 0, end: 8)]

    /// Makes `video`, shrinks it under `limit` and reads the copy back.
    func shrink(_ video: TestVideo, under limit: Int, with editor: VideoEditor? = nil, turned: Bool = false) async throws -> (file: VideoFile, copy: Watched) {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("small.mp4")
            try await video.write(to: source)
            let file = try await (editor ?? self.editor).shrink(source, under: limit, to: output)
            #expect(file.url == output)
            return (file, try await Watched(output, turned: turned))
        }
    }

    @Test(arguments: zip([100_000, 45_000, 30_000], [5.0, 2.0, 1.0]))
    func theCopyIsUnderTheLimitWithItsLengthTimingAndSoundKept(limit: Int, framesPerSecond: Double) async throws {
        let (file, copy) = try await shrink(Self.busy, under: limit)
        #expect(copy.bytes <= limit, "\(copy.bytes) bytes")
        // And not far under: the bits the limit allows are spent on the picture.
        #expect(copy.bytes > limit / 2, "\(copy.bytes) bytes")
        #expect(abs(file.seconds - 8) < 0.02)
        // Second 5 of the copy shows second 5 of the source, and sounds like it.
        expect(copy, holds: Self.whole, everyFrame: false)
        // The smaller the limit, the fewer frames a second; the picture keeps its size.
        #expect(abs(copy.framesPerSecond - framesPerSecond) < 0.01, "\(copy.framesPerSecond) frames a second")
        #expect(copy.width == 640 && copy.height == 360)
        #expect(copy.pictureKind == "avc1")
        // Sound for a model to listen to: one channel at a low rate.
        #expect(copy.soundKind == "aac ")
        #expect(copy.soundChannels == 1 && copy.soundRate == 16_000)
    }

    @Test func aCopyThatComesOutOverTheLimitIsMadeAgainSmaller() async throws {
        // An editor that aims at twice the limit, so its first try is sure to be over.
        let (_, copy) = try await shrink(Self.busy, under: 60_000, with: VideoEditor(aim: 2))
        #expect(copy.bytes <= 60_000, "\(copy.bytes) bytes")
        expect(copy, holds: Self.whole, everyFrame: false)
    }

    @Test func onTheLastStepThePictureIsMadeSmaller() async throws {
        // 1280 by 960 for 4 seconds, with room for only the last step: one frame a second, 720 high.
        let (_, copy) = try await shrink(TestVideo(seconds: 4, width: 1280, height: 960), under: 30_000)
        #expect(copy.bytes <= 30_000, "\(copy.bytes) bytes")
        #expect(copy.width == 960 && copy.height == 720)
        #expect(abs(copy.framesPerSecond - 1) < 0.01)
        expect(copy, holds: [VideoRange(start: 0, end: 4)], everyFrame: false)
    }

    @Test func aVideoWithNoSoundShrinksToOneWithNoSound() async throws {
        let (_, copy) = try await shrink(TestVideo(seconds: 4, sound: false), under: 40_000)
        #expect(copy.soundKind == nil)
        #expect(copy.bytes <= 40_000)
        expect(copy, holds: [VideoRange(start: 0, end: 4)], everyFrame: false, sound: false)
    }

    @Test func aVideoStoredOnItsSideIsShrunkTheRightWayUp() async throws {
        let (_, copy) = try await shrink(TestVideo(seconds: 3, turned: true), under: 60_000, turned: true)
        #expect(copy.width == 180 && copy.height == 320)
        #expect(copy.turn == .identity)
        expect(copy, holds: [VideoRange(start: 0, end: 3)], everyFrame: false)
    }

    @Test func aVideoTooLongForTheLimitIsRefusedWithTheLengthThatFits() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("small.mp4")
            try await TestVideo(seconds: 30).write(to: source)
            let refusal = VideoError("The video is 30 seconds long. About 18 seconds is the most that fits in 40 KB "
                + "and can still be read. Cut it shorter first")
            await #expect(throws: refusal) { try await editor.shrink(source, under: 40_000, to: output) }
            #expect(!FileManager.default.fileExists(atPath: output.path))

            // And that is true: 18 seconds of it do fit.
            let shorter = folder.appendingPathComponent("shorter.mp4")
            _ = try await editor.cut(source, keeping: [VideoRange(start: 0, end: 18)], to: shorter)
            let file = try await editor.shrink(shorter, under: 40_000, to: output)
            let copy = try await Watched(output)
            #expect(copy.bytes <= 40_000, "\(copy.bytes) bytes")
            #expect(abs(file.seconds - 18) < 0.02)
            expect(copy, holds: [VideoRange(start: 0, end: 18)], everyFrame: false)
        }
    }
}
