import AppKit
import ApplicationServices
import Foundation
import ImageIO
import SuperSonicTypes
import Testing
@testable import MacControl

/// Screenshots: how long they take, that a known button's centre lands on the right
/// pixel, on a plain and on a Retina display, and that our own windows are left out.
extension LiveChecks {
    @Suite struct LiveScreenshots {
        struct Pixels {
            let width: Int, height: Int
            let data: [UInt8]

            init?(jpeg: Data) {
                guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                width = image.width
                height = image.height
                var bytes = [UInt8](repeating: 0, count: width * height * 4)
                guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                data = bytes
            }

            func color(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
                let i = (max(0, min(height - 1, y)) * width + max(0, min(width - 1, x))) * 4
                return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
            }
        }

        static func isOrange(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 190 && c.g > 90 && c.g < 200 && c.b < 110 && c.r - c.b > 110 }
        static func isMagenta(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 200 && c.g < 90 && c.b > 200 }

        /// Checks one picture against Calculator's Equals button (orange) and its 7 (not orange).
        static func check(_ shot: Screenshot, _ what: String, equals: ScreenElement, seven: ScreenElement) {
            guard let pixels = Pixels(jpeg: shot.jpeg) else { Issue.record("\(what): the JPEG does not decode"); return }
            #expect(pixels.width == Int(shot.pixelSize.width) && pixels.height == Int(shot.pixelSize.height), "\(what): pixelSize is not the JPEG's size")
            #expect(max(pixels.width, pixels.height) <= 1280, "\(what): longer than 1280 pixels")
            let centre = CGPoint(x: equals.frame.midX, y: equals.frame.midY)
            guard let at = shot.pixel(forScreenPoint: centre), let other = shot.pixel(forScreenPoint: CGPoint(x: seven.frame.midX, y: seven.frame.midY)) else {
                Issue.record("\(what): the button is outside the picture's frame \(shot.frame)"); return
            }
            // Not the very centre: the "=" sign is drawn there in white. A quarter of the way in from the left edge.
            let quarter = shot.pixel(forScreenPoint: CGPoint(x: equals.frame.minX + equals.frame.width * 0.25, y: equals.frame.midY))!
            let c = pixels.color(Int(quarter.x), Int(quarter.y))
            let o = pixels.color(Int(other.x) - Int(Double(pixels.width) / Double(shot.frame.width) * 12), Int(other.y))
            // Walk left and right from there to the ends of the orange: they should be the button's edges.
            var left = Int(quarter.x), right = Int(quarter.x)
            while left > 0, isOrange(pixels.color(left - 1, Int(at.y) - Int(Double(pixels.height) / Double(shot.frame.height) * 14))) { left -= 1 }
            while right < pixels.width - 1, isOrange(pixels.color(right + 1, Int(at.y) - Int(Double(pixels.height) / Double(shot.frame.height) * 14))) { right += 1 }
            let leftPoint = shot.screenPoint(forPixel: CGPoint(x: left, y: Int(at.y))).x
            let rightPoint = shot.screenPoint(forPixel: CGPoint(x: right + 1, y: Int(at.y))).x
            Live.note("\(what): \(pixels.width)x\(pixels.height) px for \(Int(shot.frame.width))x\(Int(shot.frame.height)) pt at \(Int(shot.frame.minX)),\(Int(shot.frame.minY)), \(shot.jpeg.count / 1024) KB; Equals maps to pixel \(Int(at.x)),\(Int(at.y)) colour \(c) orange \(isOrange(c)); 7 colour \(o) orange \(isOrange(o)); orange runs from x=\(String(format: "%.1f", leftPoint)) to \(String(format: "%.1f", rightPoint)) pt, button is \(equals.frame.minX) to \(equals.frame.maxX)")
            #expect(isOrange(c), "\(what): the Equals button's place in the picture is not orange")
            #expect(!isOrange(o), "\(what): the 7 button's place in the picture is orange")
            // The orange disc sits in the middle of the button's frame, a few points in from each
            // side. A picture mapped even two points off would show one gap wider than the other.
            let (gapLeft, gapRight) = (leftPoint - equals.frame.minX, equals.frame.maxX - rightPoint)
            #expect(gapLeft >= 0 && gapLeft <= 8 && gapRight >= 0 && gapRight <= 8 && abs(gapLeft - gapRight) <= 2,
                    "\(what): the orange does not line up with the button's frame (gaps \(gapLeft) and \(gapRight) points)")
        }

        @Test func screenshotMapsPointsToPixels() async throws {
            let bundle = "com.apple.calculator"
            let before = FrontApps.current()
            let wasRunning = Live.isRunning(bundle)
            _ = try await Live.mac.open(app: "calculator")
            #expect(await Live.wait { Live.frontBundle() == bundle })
            await Live.pause(0.5)
            guard let pid = FrontApps.current()?.pid, Live.frontBundle() == bundle else { return }
            let window = await Live.onQueue { AXElement.application(pid).element(kAXFocusedWindowAttribute) }
            let home = await Live.onQueue { window?.frame?.origin }

            // On each display: the one it opened on, then the main one, then the next one if there is one.
            var places: [CGPoint?] = [nil]
            for d in ScreenCapture.displays().prefix(2) { places.append(CGPoint(x: d.frame.minX + 180, y: d.frame.minY + 140)) }
            for place in places {
                if let place, let window {
                    var p = place
                    await Live.onQueue { _ = window.set(kAXPositionAttribute, AXValueCreate(.cgPoint, &p)!) }
                    await Live.pause(0.5)
                }
                let snap = await Live.mac.snapshot()
                guard snap.bundleID == bundle,
                      let equals = snap.elements.first(where: { $0.label == "Equals" }), let seven = snap.elements.first(where: { $0.label == "7" }) else {
                    Issue.record("Calculator is not in front"); continue
                }
                let display = ShotGeometry.display(for: snap.windowFrame, among: ScreenCapture.displays())
                let where_ = "display at \(Int(display?.frame.minX ?? 0)),\(Int(display?.frame.minY ?? 0)) scale \(display?.scale ?? 0)"
                var t = Live.now()
                let windowShot = try await Live.mac.screenshot(windowOnly: true)
                let windowTime = Live.now() - t
                t = Live.now()
                let displayShot = try await Live.mac.screenshot(windowOnly: false)
                let displayTime = Live.now() - t
                Live.note("screenshot on \(where_): window \(Live.ms(windowTime)), whole display \(Live.ms(displayTime))")
                #expect(windowShot.frame == snap.windowFrame.intersection(display?.frame ?? .infinite).integral)
                #expect(displayShot.frame == display?.frame)
                Self.check(windowShot, "  window shot", equals: equals, seven: seven)
                Self.check(displayShot, "  display shot", equals: equals, seven: seven)
            }
            // Timing over a few runs, once warm.
            var times: [TimeInterval] = []
            for _ in 0..<5 { let t = Live.now(); _ = try await Live.mac.screenshot(windowOnly: true); times.append(Live.now() - t) }
            Live.note("screenshot of the window, 5 runs: \(times.sorted().map(Live.ms))")

            if let home, let window {
                var p = home
                await Live.onQueue { _ = window.set(kAXPositionAttribute, AXValueCreate(.cgPoint, &p)!) }
            }
            if !wasRunning { await Live.quit(bundle) }
            await Live.restoreFront(before)
        }

        @Test func screenshotLeavesOutOurOwnWindows() async throws {
            // A magenta square of our own, floating over the middle of the main display.
            let displays = ScreenCapture.displays()
            let main = try #require(displays.first)
            let spot = CGRect(x: main.frame.midX - 60, y: main.frame.midY - 60, width: 120, height: 120)
            let window: NSWindow = await MainActor.run {
                _ = NSApplication.shared
                NSApp.setActivationPolicy(.accessory)
                // AppKit counts from the bottom left of the main display.
                let rect = NSRect(x: spot.minX, y: main.frame.height - spot.maxY, width: spot.width, height: spot.height)
                let w = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                w.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
                w.level = .floating
                w.ignoresMouseEvents = true
                w.isReleasedWhenClosed = false
                w.orderFrontRegardless()
                w.display()
                return w
            }
            let own = ProcessInfo.processInfo.processIdentifier
            let shown = await Live.wait(upTo: 3) { WindowList.onScreen().contains { $0.pid == own && $0.frame.width == 120 } }
            #expect(shown, "our own window did not get on screen")
            await Live.pause(0.3)
            let middle = CGPoint(x: spot.midX, y: spot.midY)

            // Seen when nothing is left out (proof the square is really there to be seen)...
            let everything = try await ScreenCapture.take(window: main.frame, windowOnly: false, excluding: -1)
            let seen = Pixels(jpeg: everything.jpeg).map { p -> Bool in
                let at = everything.pixel(forScreenPoint: middle)!
                return Self.isMagenta(p.color(Int(at.x), Int(at.y)))
            } ?? false
            // ...and gone from what the controller hands out.
            let shot = try await ScreenCapture.take(window: main.frame, windowOnly: false, excluding: own)
            let leaked = Pixels(jpeg: shot.jpeg).map { p -> Bool in
                let at = shot.pixel(forScreenPoint: middle)!
                return Self.isMagenta(p.color(Int(at.x), Int(at.y)))
            } ?? true
            Live.note("own window: magenta seen when nothing is left out: \(seen); in the controller's picture: \(leaked)")
            #expect(seen, "the test window never showed up in a picture, so this proves nothing")
            #expect(!leaked, "SuperSonic's own window is in the screenshot")
            await MainActor.run { window.orderOut(nil); window.close() }
        }
    }
}
