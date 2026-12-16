import AVFoundation
import Foundation
import SuperSonicTypes
import Testing
@testable import SonicVideo

/// Checks a result against the stretches of a test video it should hold, one after the
/// other. Every frame must be the source's frame for its moment, to within a frame, and the
/// sound at every moment must be that moment's tone. `everyFrame` also asks for all thirty
/// frames of each second, as a cut keeps them.
func expect(_ result: Watched, holds pieces: [VideoRange], everyFrame: Bool = true, sound: Bool = true,
            at place: SourceLocation = #_sourceLocation) {
    let rate = Double(TestVideo.framesPerSecond)
    let total = pieces.reduce(0) { $0 + $1.length }
    #expect(abs(result.seconds - total) < 0.5 / rate, "the result is \(result.seconds) s long, not \(total)", sourceLocation: place)
    #expect(result.frames.first?.time == 0, sourceLocation: place)
    if everyFrame {
        #expect(abs(result.frames.count - Int((total * rate).rounded())) <= 1, "\(result.frames.count) frames", sourceLocation: place)
    }

    /// The moment of the source that belongs at `time` of the result, and how far that is from a join.
    func source(at time: Double) -> (moment: Double, fromJoin: Double)? {
        var starts = 0.0
        for piece in pieces {
            if time < starts + piece.length {
                return (piece.start + time - starts, min(time - starts, starts + piece.length - time))
            }
            starts += piece.length
        }
        return nil
    }

    var wrongFrames: [String] = []
    for frame in result.frames {
        guard let (moment, _) = source(at: frame.time) else { continue }
        let wanted = moment * rate
        if abs(Double(frame.seen.number) - wanted) > 1.01 || !frame.seen.marksInPlace {
            wrongFrames.append("at \(frame.time) s: frame \(frame.seen.number), wanted \(wanted)")
        }
    }
    #expect(wrongFrames.isEmpty, "\(wrongFrames.prefix(5))", sourceLocation: place)

    guard sound else { return }
    var wrongTones: [String] = []
    var heard = 0
    for step in 0..<Int(total / 0.02) {
        let time = Double(step) * 0.02
        // Listen only where one tone fills the 40 ms: not across the turn of a second, not across a join.
        guard let (moment, fromJoin) = source(at: time), fromJoin > 0.07,
              moment - moment.rounded(.down) > 0.03, moment - moment.rounded(.down) < 0.93 else { continue }
        heard += 1
        let tone = result.tone(at: time)
        if tone != Int(moment) { wrongTones.append("at \(time) s: tone \(tone.map(String.init) ?? "none"), wanted \(Int(moment))") }
    }
    #expect(heard > Int(total * 20), sourceLocation: place)
    #expect(wrongTones.isEmpty, "\(wrongTones.prefix(5))", sourceLocation: place)
}

@Suite struct CutTests {
    let editor = VideoEditor()

    /// Makes `video`, cuts `stretches` out of it and reads the result back.
    func cut(_ video: TestVideo, keeping stretches: [VideoRange], turned: Bool = false) async throws -> (file: VideoFile, result: Watched) {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await video.write(to: source)
            let file = try await editor.cut(source, keeping: stretches, to: output)
            #expect(file.url == output)
            return (file, try await Watched(output, turned: turned))
        }
    }

    @Test func oneStretchHoldsThoseFramesAndThatSound() async throws {
        let stretch = VideoRange(start: 1.5, end: 3.5)
        let (file, result) = try await cut(TestVideo(), keeping: [stretch])
        #expect(abs(file.seconds - 2) < 0.02)
        expect(result, holds: [stretch])
    }

    @Test func stretchesComeOutInTheOrderGivenWithPictureAndSoundInStep() async throws {
        // A late one, then an early one, then a short one from between them.
        let stretches = [VideoRange(start: 5, end: 6), VideoRange(start: 1, end: 2.5), VideoRange(start: 3.2, end: 3.7)]
        let (file, result) = try await cut(TestVideo(), keeping: stretches)
        #expect(abs(file.seconds - 3) < 0.02)
        expect(result, holds: stretches)
    }

    @Test func aStretchPastEitherEndIsHeldInsideTheVideo() async throws {
        let stretches = [VideoRange(start: 6.5, end: 20), VideoRange(start: 30, end: 40), VideoRange(start: -3, end: 1)]
        let (_, result) = try await cut(TestVideo(), keeping: stretches)
        expect(result, holds: [VideoRange(start: 6.5, end: 8), VideoRange(start: 0, end: 1)])
    }

    @Test func theCutIsAnMP4OfH264AndAACTheSizeOfTheSource() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await TestVideo(seconds: 3).write(to: source)
            _ = try await editor.cut(source, keeping: [VideoRange(start: 1, end: 2)], to: output)
            let result = try await Watched(output)
            #expect(try Data(contentsOf: output).subdata(in: 4..<12) == Data("ftypmp42".utf8))
            #expect(result.pictureKind == "avc1")
            #expect(result.soundKind == "aac ")
            #expect(result.width == 320 && result.height == 180)
            // The test video's sound is on two channels at 44.1 kHz, and so is the cut's.
            #expect(result.soundChannels == 2 && result.soundRate == 44_100)
        }
    }

    @Test func anEmptyListIsRefusedInPlainWords() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await TestVideo(seconds: 2).write(to: source)
            await #expect(throws: VideoError("No stretch of the video was given to keep")) {
                try await editor.cut(source, keeping: [], to: output)
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func stretchesWithNothingOfTheVideoInThemAreRefused() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await TestVideo(seconds: 2).write(to: source)
            // After the end, no length, backwards, and shorter than one frame.
            let nothing = [VideoRange(start: 9, end: 12), VideoRange(start: 1, end: 1), VideoRange(start: 1.5, end: 0.5),
                           VideoRange(start: 1, end: 1.01)]
            await #expect(throws: VideoError("None of those times are in the video. It is 2 seconds long")) {
                try await editor.cut(source, keeping: nothing, to: output)
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func aVideoWithNoSoundCutsToOneWithNoSound() async throws {
        let stretches = [VideoRange(start: 2, end: 3), VideoRange(start: 0.5, end: 1)]
        let (_, result) = try await cut(TestVideo(seconds: 4, sound: false), keeping: stretches)
        #expect(result.soundKind == nil)
        expect(result, holds: stretches, sound: false)
    }

    @Test func aVideoStoredOnItsSideComesOutTheRightWayUp() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await TestVideo(seconds: 4, turned: true).write(to: source)
            // First, that the test video is what it claims to be: a player turns it a quarter
            // clockwise, so it reads right only when read that way.
            let asShown = try await Watched.shown(in: source, at: 1.01, turned: true)
            #expect(asShown == Seen(number: 30, marksInPlace: true))
            #expect(try await Watched.shown(in: source, at: 1.01, turned: false).marksInPlace == false)

            let stretch = VideoRange(start: 1, end: 3)
            _ = try await editor.cut(source, keeping: [stretch], to: output)
            let result = try await Watched(output, turned: true)
            // Tall, with the turn in the pixels: a reader that ignores the file's note still sees it upright.
            #expect(result.width == 180 && result.height == 320)
            #expect(result.turn == .identity)
            expect(result, holds: [stretch])
        }
    }

    @Test func soundThatStartsLateAndEndsEarlyStaysWithItsPicture() async throws {
        // Sound from second 2 to second 6 of 8. The first stretch runs out of sound half way and
        // the second has none until half way: neither may slide into the other's silence.
        let stretches = [VideoRange(start: 5, end: 7), VideoRange(start: 1, end: 3)]
        let (_, result) = try await cut(TestVideo(soundFrom: 2, soundUntil: 6), keeping: stretches)
        #expect(result.tone(at: 0.1) == 5)
        #expect(result.tone(at: 0.9) == 5)
        for silent in [1.1, 1.5, 1.9, 2.1, 2.5, 2.9] { #expect(result.tone(at: silent) == nil, "at \(silent) s") }
        #expect(result.tone(at: 3.1) == 2)
        #expect(result.tone(at: 3.9) == 2)
        expect(result, holds: stretches, sound: false)
    }

    @Test func soundThatRunsOnPastThePictureAddsNoBlackFrames() async throws {
        // Four seconds of picture under five of sound. A stretch to the end ends where the picture does.
        let (file, result) = try await cut(TestVideo(seconds: 4, soundUntil: 5), keeping: [VideoRange(start: 3, end: 10)])
        #expect(abs(file.seconds - 1) < 0.02)
        expect(result, holds: [VideoRange(start: 3, end: 4)])
    }

    @Test func anExistingFileIsNeverWrittenOver() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("taken.mp4")
            try await TestVideo(seconds: 2).write(to: source)
            try Data("keep me".utf8).write(to: output)
            let whole = [VideoRange(start: 0, end: 2)]
            let refusal = VideoError("There is already a file named 'taken.mp4'. Choose another name")
            await #expect(throws: refusal) { try await editor.cut(source, keeping: whole, to: output) }
            await #expect(throws: refusal) { try await editor.shrink(source, under: 1_000_000, to: output) }
            #expect(try Data(contentsOf: output) == Data("keep me".utf8))

            // The source least of all.
            let before = try Data(contentsOf: source)
            let onto = VideoError("There is already a file named 'source.mov'. Choose another name")
            await #expect(throws: onto) { try await editor.cut(source, keeping: whole, to: source) }
            await #expect(throws: onto) { try await editor.shrink(source, under: 1_000_000, to: source) }
            #expect(try Data(contentsOf: source) == before)
        }
    }

    @Test func aCancelledCutStopsAndLeavesNoFile() async throws {
        try await withScratch { folder in
            let source = folder.appendingPathComponent("source.mov"), output = folder.appendingPathComponent("cut.mp4")
            try await TestVideo(seconds: 2).write(to: source)
            let work = Task {
                // Cancelled before it starts, so there is no race with a cut that is quick.
                withUnsafeCurrentTask { $0?.cancel() }
                return try await editor.cut(source, keeping: [VideoRange(start: 0, end: 2)], to: output)
            }
            await #expect(throws: CancellationError.self) { try await work.value }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }
}
