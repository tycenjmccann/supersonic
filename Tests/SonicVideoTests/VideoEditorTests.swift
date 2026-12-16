import AVFoundation
import Foundation
import SuperSonicTypes
import Testing
@testable import SonicVideo

@Suite struct VideoEditorTests {
    let editor = VideoEditor()

    @Test func theLengthIsTheVideosOwn() async throws {
        try await withScratch { folder in
            let long = folder.appendingPathComponent("long.mov"), short = folder.appendingPathComponent("short.mov")
            try await TestVideo(seconds: 7).write(to: long)
            try await TestVideo(seconds: 2, sound: false).write(to: short)
            #expect(abs(try await editor.seconds(of: long) - 7) < 0.02)
            #expect(abs(try await editor.seconds(of: short) - 2) < 0.02)
        }
    }

    @Test func aMissingFileIsSaidInPlainWords() async throws {
        try await withScratch { folder in
            let nowhere = folder.appendingPathComponent("holiday.mov"), output = folder.appendingPathComponent("out.mp4")
            let missing = VideoError("There is no file named 'holiday.mov'")
            await #expect(throws: missing) { try await editor.seconds(of: nowhere) }
            await #expect(throws: missing) { try await editor.cut(nowhere, keeping: [VideoRange(start: 0, end: 1)], to: output) }
            await #expect(throws: missing) { try await editor.shrink(nowhere, under: 1_000_000, to: output) }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func aFileThatIsNotAVideoIsSaidInPlainWords() async throws {
        try await withScratch { folder in
            let output = folder.appendingPathComponent("out.mp4")
            // Text with a video's name, a file with sound and no picture, and a folder.
            let text = folder.appendingPathComponent("notes.mp4")
            try Data("Milk, eggs, flour.".utf8).write(to: text)
            let song = folder.appendingPathComponent("song.m4a")
            try await writeSoundOnly(to: song)
            let inner = folder.appendingPathComponent("clips.mov")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)

            for (file, name) in [(text, "notes.mp4"), (song, "song.m4a"), (inner, "clips.mov")] {
                let refusal = VideoError("'\(name)' is not a video")
                await #expect(throws: refusal) { try await editor.seconds(of: file) }
                await #expect(throws: refusal) { try await editor.cut(file, keeping: [VideoRange(start: 0, end: 1)], to: output) }
                await #expect(throws: refusal) { try await editor.shrink(file, under: 1_000_000, to: output) }
            }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    /// Two seconds of tone in a file that has no picture.
    private func writeSoundOnly(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Tone.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for second in 0..<2 {
            let buffer = try #require(Tone.buffer(second: second))
            while !input.isReadyForMoreMediaData { await Task.yield() }
            #expect(input.append(buffer))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }
}
