// Draws the app's own interface to PNG files without showing anything on
// screen: `SuperSonic --shot hud-speaking-dark --out speaking.png`.
//
// The views are put in a window that is never shown and drawn into a
// bitmap. Unlike SwiftUI's ImageRenderer this goes through AppKit, so
// pickers and text fields are drawn too. The process never becomes a
// visible app (activation policy "prohibited"), so it cannot take the
// keyboard from whoever is using the Mac.
import AppKit
import SwiftUI

@MainActor
enum ShotRunner {
    static func run(name: String, out: String?, scale: Double) -> Int32 {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let shots = ShotCatalog.all()
        if name == "list" {
            for shot in shots { print(shot.name.padding(toLength: 32, withPad: " ", startingAt: 0) + shot.about) }
            print("\nAdd -light or -dark to a name (dark when left off). `--shot all --out <folder>` draws every one in both.")
            return 0
        }
        guard let out else { return fail("--shot \(name) needs --out.") }
        if name == "all" {
            let folder = URL(fileURLWithPath: out, isDirectory: true)
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
                return fail("Could not make the folder \(out): \(error.localizedDescription)")
            }
            for shot in shots where shot.inAll {
                for dark in shot.fixedAppearance ? [true] : [false, true] {
                    let file = shot.fixedAppearance ? "\(shot.name).png" : "\(shot.name)-\(dark ? "dark" : "light").png"
                    guard write(shot, dark: dark, scale: scale, to: folder.appendingPathComponent(file)) else { return 1 }
                }
            }
            return 0
        }
        var base = name
        var dark = true
        if name.hasSuffix("-light") {
            base = String(name.dropLast("-light".count))
            dark = false
        } else if name.hasSuffix("-dark") {
            base = String(name.dropLast("-dark".count))
        }
        guard let shot = shots.first(where: { $0.name == base }) else {
            return fail("There is no shot called \(base). Try --shot list.")
        }
        return write(shot, dark: dark, scale: scale, to: URL(fileURLWithPath: out)) ? 0 : 1
    }

    private static func write(_ shot: Shot, dark: Bool, scale: Double, to url: URL) -> Bool {
        guard let png = render(shot.view(), dark: dark, scale: shot.pixelExact ? 1 : scale) else {
            _ = fail("Could not draw \(shot.name).")
            return false
        }
        do {
            try png.write(to: url)
            print(url.path)
            return true
        } catch {
            _ = fail("Could not write \(url.path): \(error.localizedDescription)")
            return false
        }
    }

    /// One view, at its own natural size, as PNG data.
    static func render(_ view: AnyView, dark: Bool, scale: Double) -> Data? {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        guard size.width >= 1, size.height >= 1 else { return nil }
        host.frame = CGRect(origin: .zero, size: size)
        // Never ordered in: it exists only so the views have a window to take their appearance from.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)
        else { return nil }
        // The bitmap's size in points tells AppKit how many pixels each point gets.
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }
}
