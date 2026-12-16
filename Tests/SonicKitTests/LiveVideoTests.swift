// Checks against the real video model on Amazon Bedrock. They run only when
// SUPERSONIC_LIVE_AWS is set, because they need an AWS sign-in with access to
// the model and every call is billed:
//
//   SUPERSONIC_LIVE_AWS=1 swift test --filter SonicKitTests.LiveVideoChecks
//
// The sign-in is the shell's (AWS_PROFILE, or the default profile). They make
// their own small movie, play nothing and leave nothing behind.
import AVFoundation
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

enum LiveVideo {
    static let enabled = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_AWS"] != nil

    /// A silent movie made here: grey, and red all over from `red.lowerBound`
    /// to `red.upperBound` seconds. 640 x 360 (the model takes nothing smaller
    /// than 360 x 360), ten pictures a second.
    static func movie(seconds: Double, red: ClosedRange<Double>, at url: URL) async throws {
        let (width, height, rate) = (640, 360, 10)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoError("The test movie could not be started.") }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<Int(seconds * Double(rate)) {
            let time = Double(frame) / Double(rate)
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made)
            guard let buffer = made else { throw VideoError("The test movie could not get a picture buffer.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let pixel: [UInt8] = red.contains(time) ? [20, 20, 230, 255] : [128, 128, 128, 255]  // blue, green, red, alpha
            if let base = CVPixelBufferGetBaseAddress(buffer) { memset_pattern4(base, pixel, CVPixelBufferGetBytesPerRow(buffer) * height) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            for _ in 0..<5000 where !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate))) else {
                throw writer.error ?? VideoError("The test movie could not take a picture.")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VideoError("The test movie could not be finished.") }
    }

    /// A folder for one check, removed when `body` is done.
    static func inFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sonickit-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await body(folder)
    }

    static var settings: AWSSettings {
        let environment = ProcessInfo.processInfo.environment
        return AWSSettings(region: environment["AWS_REGION"] ?? environment["AWS_DEFAULT_REGION"] ?? "us-east-1")
    }
}

@Suite("Live video", .serialized, .enabled(if: LiveVideo.enabled), .timeLimit(.minutes(5)))
struct LiveVideoChecks {
    @Test func theStretchAskedForIsFoundToWithinTwoSeconds() async throws {
        try await LiveVideo.inFolder { folder in
            let clip = folder.appendingPathComponent("red.mp4")
            try await LiveVideo.movie(seconds: 14, red: 4...8.95, at: clip)  // red from 0:04 to 0:09
            let video = BedrockVideo(settings: LiveVideo.settings)
            let began = Date()
            let found = try await video.find("Find the stretch where the whole picture is red.", in: clip, atMost: 3)
            print("LIVE | \(await video.resolvedModel()) answered in \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(found)")
            let first = try #require(found.first)
            #expect(abs(first.range.start - 4) <= 2 && abs(first.range.end - 9) <= 2, "\(first.range)")
            #expect(!first.what.isEmpty && !first.what.contains("\n"))
        }
    }

    @Test func eachRegionOfTheAppAnswersThroughTheProfileItOffers() async throws {
        try await LiveVideo.inFolder { folder in
            let clip = folder.appendingPathComponent("red.mp4")
            try await LiveVideo.movie(seconds: 8, red: 2...4.95, at: clip)
            for region in SonicText.regions {
                let video = BedrockVideo(settings: AWSSettings(region: region))
                let began = Date()
                let found = try await video.find("Find the stretch where the whole picture is red.", in: clip, atMost: 1)
                let id = await video.resolvedModel()
                print("LIVE | \(region): \(id) answered in \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(found.map(\.range))")
                #expect(found.count == 1, "\(region)")
                // Through an inference profile of the Region, never by the bare model id.
                #expect(id != BedrockVideo.defaultModel && VisionModels.base(id) == BedrockVideo.defaultModel, "\(region): \(id)")
            }
        }
    }

    @Test func aFileThatIsNotAVideoIsSaidInPlainWords() async throws {
        try await LiveVideo.inFolder { folder in
            let notes = folder.appendingPathComponent("notes.mp4")
            try Data("These are notes, not a movie.\n".utf8).write(to: notes)
            let video = BedrockVideo(settings: LiveVideo.settings)
            await #expect(throws: VideoError("The video model could not read the file as a video. Check that it plays, or save it again as an MP4 file.")) {
                try await video.find("Find the best part.", in: notes, atMost: 1)
            }
        }
    }
}
