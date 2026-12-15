// Pictures of the screen for the vision model: one display, or the part of it
// a window covers, as a JPEG no larger than it needs to be. SuperSonic's own
// windows are left out, so the model never sees (or clicks) the agent itself.
//
// The display list, the capture filter and the JPEG writing are adapted from
// Freefall (MIT License, Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/Displays.swift and Capture.swift. See
// THIRD-PARTY-NOTICES.md.
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import SuperSonicTypes
import UniformTypeIdentifiers

enum ScreenCapture {
    static let jpegQuality = 0.7

    /// Every display in use, the main one first.
    static func displays() -> [DisplayInfo] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.prefix(Int(count)).map { id in
            let frame = CGDisplayBounds(id)
            var scale: CGFloat = 1
            if let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 {
                scale = CGFloat(mode.pixelWidth) / CGFloat(mode.width)
            }
            return DisplayInfo(id: id, frame: frame, scale: scale)
        }
    }

    /// A picture of `window` (screen points) or, when `windowOnly` is false or there is no
    /// window, of the whole display the window is on.
    static func take(window: CGRect?, windowOnly: Bool, excluding own: pid_t) async throws -> Screenshot {
        let all = displays()
        guard let display = ShotGeometry.display(for: window ?? all.first?.frame ?? .zero, among: all) else {
            throw MacControlError("No display to take a picture of")
        }
        var area = display.frame
        if windowOnly, let window, let part = ShotGeometry.crop(window, to: display) { area = part }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw MacControlError("Screen Recording permission is off")
        }
        guard let screen = content.displays.first(where: { $0.displayID == display.id }) else {
            throw MacControlError("The display went away before the picture was taken")
        }
        let ours = content.applications.filter { $0.processID == own }
        let filter = SCContentFilter(display: screen, excludingApplications: ours, exceptingWindows: [])

        let size = ShotGeometry.pixelSize(points: area.size, scale: display.scale)
        let config = SCStreamConfiguration()
        // Where to cut, counted from the display's own top-left corner.
        config.sourceRect = CGRect(x: area.minX - display.frame.minX, y: area.minY - display.frame.minY,
                                   width: area.width, height: area.height)
        config.width = size.width
        config.height = size.height
        // The cut fills the picture edge to edge. Otherwise a rounding difference in the
        // proportions would add a sliver of black and shift every point mapped back.
        config.scalesToFit = true
        config.preservesAspectRatio = false
        config.showsCursor = false

        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw MacControlError("Could not take the picture: \(error.localizedDescription)")
        }
        guard let jpeg = jpeg(image) else { throw MacControlError("Could not turn the picture into a JPEG") }
        return Screenshot(jpeg: jpeg, pixelSize: CGSize(width: image.width, height: image.height), frame: area)
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
