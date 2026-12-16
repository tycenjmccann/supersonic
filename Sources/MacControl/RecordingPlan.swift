// What a recording takes in and what its file is called. Pure, apart from
// looking for a free file name: tests check it with numbers.
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Which display is recorded, at how many pixels, and whether the microphone is in it.
struct RecordingPlan: Equatable {
    /// A recording is for a short post: no edge longer than this, in pixels.
    static let longestEdge = 1920
    static let framesPerSecond: Int32 = 30

    let display: UInt32
    let width: Int
    let height: Int
    let microphone: Bool

    /// The display that shows most of `window` (the main one when there is no window),
    /// at its own pixel size shrunk to fit `longestEdge`, never enlarged. Each side is
    /// an even number of pixels, which H.264 needs.
    static func make(window: CGRect?, displays: [DisplayInfo], microphone: Bool) -> RecordingPlan? {
        guard let display = ShotGeometry.display(for: window ?? .null, among: displays) else { return nil }
        let size = ShotGeometry.pixelSize(points: display.frame.size, scale: display.scale, longestEdge: longestEdge)
        return RecordingPlan(display: display.id, width: size.width - size.width % 2,
                             height: size.height - size.height % 2, microphone: microphone)
    }

    /// The capture settings for this plan.
    @available(macOS 15.0, *)
    var configuration: SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        // The display fills the picture edge to edge: no sliver of black from rounding.
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        config.capturesAudio = true
        // The assistant's own voice belongs in the recording.
        config.excludesCurrentProcessAudio = false
        config.captureMicrophone = microphone
        return config
    }

    /// "Recording 2026-03-09 at 14.05.07.mp4": named by when it started, so the files sort by time.
    static func fileName(at start: Date, in zone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Recording \(format.string(from: start)).mp4"
    }

    /// A file in `folder` for a recording that starts now. Never one that is already there.
    static func file(in folder: URL, at start: Date, in zone: TimeZone = .current) -> URL {
        let name = fileName(at: start, in: zone)
        var url = folder.appendingPathComponent(name)
        var copy = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(name.replacingOccurrences(of: ".mp4", with: " \(copy).mp4"))
            copy += 1
        }
        return url
    }
}
