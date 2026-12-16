// Checks that record the real screen for a few seconds and read the file back
// with AVFoundation, and one that asks Spotlight for real. They run only when
// SUPERSONIC_LIVE_RECORD is set:
//
//   SUPERSONIC_LIVE_RECORD=1 swift test --filter MacControlTests.LiveRecording
//
// They move nothing, press nothing, open nothing and make no sound. macOS shows
// its recording mark in the menu bar while a recording runs. The process that
// runs them needs Screen Recording permission.
import AVFoundation
import CoreGraphics
import CoreServices
import Foundation
import ImageIO
import SuperSonicTypes
import Testing
import UniformTypeIdentifiers
import VideoToolbox
@testable import MacControl

extension Live {
    static let recording = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_RECORD"] != nil
}

@Suite("Live recording", .serialized, .enabled(if: Live.recording))
struct LiveRecording {
    /// A folder that is not there yet, inside the live checks' scratch folder.
    static func newFolder() throws -> URL {
        try Live.scratch().appendingPathComponent("recordings-\(UUID().uuidString)")
    }

    static func files(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { folder.appendingPathComponent($0) }
    }

    static func seconds(of file: URL) async -> Double {
        (try? await AVURLAsset(url: file).load(.duration).seconds) ?? 0
    }

    /// A picture track decoded from start to end: how many pictures it has, and the last one.
    /// The number is only noted, not checked: a still screen gives few pictures whatever
    /// rate was asked for.
    static func pictures(_ track: AVAssetTrack, in asset: AVAsset) throws -> (count: Int, last: CGImage?) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var count = 0
        var last: CVPixelBuffer?
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            count += 1
            last = picture
        }
        var image: CGImage?
        if let last { VTCreateCGImageFromCVPixelBuffer(last, options: nil, imageOut: &image) }
        return (count, image)
    }

    /// A picture boiled down to 32 x 18 grey values, to tell which display it shows.
    static func thumbnail(_ image: CGImage) -> [UInt8] {
        var grey = [UInt8](repeating: 0, count: 32 * 18)
        grey.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 32,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        }
        return grey
    }

    /// How unlike two thumbnails are: 0 for the same picture, up to 255.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    static func fourLetters(_ code: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii) ?? "?"
    }

    @Test func aRecordingIsARealMovieOfTheDisplayInFront() async throws {
        let folder = try Self.newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let displays = ScreenCapture.displays()
        let plan = try #require(RecordingPlan.make(window: FrontWindow.frame(), displays: displays, microphone: microphone))
        let recorder = ScreenRecorder()

        var t = Live.now()
        try await recorder.start(in: folder)
        let began = Live.now()
        let startTook = began - t
        #expect(recorder.isRecording)
        await #expect { try await recorder.start(in: folder) } throws: { "\($0)" == "A recording is already running. Stop it before starting another." }
        #expect(recorder.isRecording, "a second start that was refused must leave the recording running")

        await Live.pause(3)
        t = Live.now()
        let ran = t - began
        let file = try await recorder.stop()
        let stopTook = Live.now() - t
        #expect(!recorder.isRecording)
        await #expect { _ = try await recorder.stop() } throws: { "\($0)" == "Nothing is being recorded. Start a recording first." }

        // What each display shows now, to compare with the end of the recording. The planned one first, while it is fresh.
        var shown: [UInt32: [UInt8]] = [:]
        for display in displays.sorted(by: { a, _ in a.id == plan.display }) {
            let shot = try await ScreenCapture.take(window: display.frame, windowOnly: false, excluding: 0)
            if let source = CGImageSourceCreateWithData(shot.jpeg as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                shown[display.id] = Self.thumbnail(image)
            }
        }

        // The file: alone in the folder asked for (which was not there before), named by its start time.
        #expect(Self.files(in: folder).map(\.lastPathComponent) == [file.url.lastPathComponent])
        #expect(file.url.lastPathComponent.range(of: #"^Recording \d{4}-\d\d-\d\d at \d\d\.\d\d\.\d\d\.mp4$"#, options: .regularExpression) != nil)
        #expect(abs(file.seconds - ran) < 0.5, "the file runs \(file.seconds) s; the recording ran \(ran) s")

        // Read back: one H.264 picture track of the planned size.
        let asset = AVURLAsset(url: file.url)
        let pictures = try await asset.loadTracks(withMediaType: .video)
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        let video = try #require(pictures.first, "no picture track")
        #expect(pictures.count == 1)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: plan.width, height: plan.height))
        let codec = try await video.load(.formatDescriptions).first.map { Self.fourLetters(CMFormatDescriptionGetMediaSubType($0)) }
        #expect(codec == "avc1")

        // Its last picture is of the display the window in front is on, not of another one.
        let decoded = try Self.pictures(video, in: asset)
        let last = Self.thumbnail(try #require(decoded.last, "the pictures do not decode"))
        let unlike = shown.mapValues { Self.difference($0, last) }
        let planned = try #require(unlike[plan.display])
        if displays.count > 1 {
            #expect(planned == unlike.values.min(), "the recording looks more like another display: \(unlike.sorted { $0.key < $1.key })")
        }

        // The Mac's sound and the microphone arrive mixed by macOS into one stereo track.
        #expect(sounds.count == 1)
        var sound = "none"
        if let track = sounds.first, let format = try await track.load(.formatDescriptions).first,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            sound = "\(Self.fourLetters(basic.mFormatID)) \(Int(basic.mSampleRate)) Hz \(basic.mChannelsPerFrame) channels"
        }

        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.url.path))?[.size] as? Int ?? 0
        Live.note("recording: start took \(Live.ms(startTook)), stop took \(Live.ms(stopTook)); display \(plan.display) of \(displays.count) recorded at \(Int(size.width))x\(Int(size.height)) \(codec ?? "?"), unlike each display by \(unlike.sorted { $0.key < $1.key }.map { "\($0.key): \(Int($0.value))" }); microphone allowed \(microphone); ran \(String(format: "%.2f", ran)) s, file runs \(String(format: "%.2f", file.seconds)) s; \(decoded.count) pictures; sound tracks \(sounds.count): \(sound); \(bytes) bytes, \(Int(Double(bytes) / file.seconds * 60)) bytes a minute")
    }

    @Test func aRecorderThatGoesAwayLeavesAFinishedFile() async throws {
        let folder = try Self.newFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var recorder: ScreenRecorder? = ScreenRecorder()
        try await recorder?.start(in: folder)
        await Live.pause(2)
        recorder = nil

        // Nothing stopped it. macOS ends the capture and finishes the file by itself.
        let t = Live.now()
        var length = 0.0
        _ = await Live.wait(upTo: 8) {
            guard let file = Self.files(in: folder).first else { return false }
            length = await Self.seconds(of: file)
            return length > 0
        }
        let took = Live.now() - t
        #expect(abs(length - 2) < 0.5, "the file runs \(length) s; the recorder lived 2 s")
        // And it has stopped growing.
        await Live.pause(1)
        let later = await Self.seconds(of: try #require(Self.files(in: folder).first))
        #expect(later == length)
        Live.note("recorder dropped after 2 s without stop: a finished file of \(String(format: "%.2f", length)) s was there \(Live.ms(took)) later")
    }

    /// Spotlight asked directly, not through the code under test: the movies that changed
    /// before ("<") or after (">") a moment, in no order.
    static func movies(changed side: String, _ moment: Date) -> MDQuery? {
        let ask = "kMDItemContentTypeTree == \"public.movie\" && kMDItemFSContentChangeDate \(side) $time.iso(\(ISO8601DateFormatter().string(from: moment)))"
        guard let search = MDQueryCreate(kCFAllocatorDefault, ask as CFString, nil, nil),
              MDQueryExecute(search, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return nil }
        return search
    }

    static func file(_ index: Int, of search: MDQuery) -> URL? {
        guard let result = MDQueryGetResultAtIndex(search, index) else { return nil }
        let path = MDItemCopyAttribute(Unmanaged<MDItem>.fromOpaque(result).takeUnretainedValue(), kMDItemPath) as? String
        return path.map { URL(fileURLWithPath: $0) }
    }

    /// Reads only. No file is opened and no file name is printed.
    @Test func spotlightFindsMoviesByNameNewestFirst() async throws {
        let finder = MacFileFinder()
        var t = Live.now()
        let newest = await finder.videos(named: "")
        let allTook = Live.now() - t
        #expect(newest.count <= 10)
        for file in newest {
            #expect(try file.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .movie) == true)
        }
        // Nothing Spotlight knows of is newer than the first one (to the whole second).
        let first = try #require(newest.first, "Spotlight knows of no movie on this Mac")
        let changed = try #require(try first.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let newer = Self.movies(changed: ">", Date(timeIntervalSince1970: changed.timeIntervalSince1970.rounded(.up)))
        #expect(newer.map(MDQueryGetResultCount) == 0, "the first file returned is not the newest movie on this Mac")

        // An old movie with capitals in its name, far from the newest: found by the words of its name in lower case.
        let twoYearsAgo = Date(timeIntervalSinceNow: -2 * 365 * 86_400)
        let recent = Self.movies(changed: ">", twoYearsAgo).map(MDQueryGetResultCount) ?? 0
        let old = Self.movies(changed: "<", twoYearsAgo).flatMap { search in
            (0..<min(200, MDQueryGetResultCount(search))).compactMap { Self.file($0, of: search) }
                .filter { $0.lastPathComponent != $0.lastPathComponent.lowercased() }
                .max { VideoSearch.words(in: $0.lastPathComponent).count < VideoSearch.words(in: $1.lastPathComponent).count }
        }
        var namedTook = 0.0
        if let old, recent >= VideoSearch.looked {
            t = Live.now()
            let found = await finder.videos(named: VideoSearch.words(in: old.lastPathComponent).joined(separator: " "))
            namedTook = Live.now() - t
            #expect(found.contains(old), "an old movie was not found by its own name (or ten newer ones have the same words)")
        } else {
            Live.note("Spotlight: finding an old movie by name was NOT checked: this Mac has no old movie with capitals in its name, or too few new ones")
        }
        Live.note("Spotlight: the ten newest of every movie in \(Live.ms(allTook)); an old movie by its name in \(Live.ms(namedTook))")
    }
}
