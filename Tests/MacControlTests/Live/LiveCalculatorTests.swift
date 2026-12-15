import AppKit
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

extension LiveChecks {
    @Suite struct LiveCalculator {
        /// What the display shows: Calculator lists the running sum and the entry as text.
        static func display(_ snap: ScreenSnapshot) -> [String] {
            snap.elements.filter { $0.role == "text" }.map(\.label)
        }

        static func button(_ label: String, in snap: ScreenSnapshot) throws -> ScreenElement {
            try #require(snap.elements.first { $0.role == "button" && $0.label == label }, "no '\(label)' button")
        }

        @Test func calculatorPressAndReadBack() async throws {
            let bundle = "com.apple.calculator"
            let wasRunning = Live.isRunning(bundle)
            let t = Live.now()
            let name = try await Live.mac.open(app: "calculator")
            Live.note("open 'calculator' -> '\(name)' in \(Live.ms(Live.now() - t)) (was running: \(wasRunning))")
            #expect(await Live.wait { Live.frontBundle() == bundle })
            await Live.pause(0.4)
            var snap = await Live.timedSnapshot("Calculator")
            Live.dump(snap, first: 60)

            // Through Accessibility: 7 x 6 = 42.
            var times: [TimeInterval] = []
            for label in ["All Clear", "7", "Multiply", "6", "Equals"] {
                let b = try Self.button(label, in: snap)
                let t = Live.now()
                try await Live.mac.press(b)
                times.append(Live.now() - t)
            }
            _ = await Live.wait(upTo: 2) { Self.display(await Live.mac.snapshot()).contains("42") }
            snap = await Live.mac.snapshot()
            Live.note("Calculator after 7 x 6 = by Accessibility press: display \(Self.display(snap)); press times \(times.map(Live.ms))")
            #expect(Self.display(snap).contains("42"))

            // With the real mouse, on whatever display Calculator is on: 8 + 5 = 13.
            times = []
            for label in ["All Clear", "8", "Add", "5", "Equals"] {
                let b = try Self.button(label, in: snap)
                let t = Live.now()
                try await Live.mac.click(at: CGPoint(x: b.frame.midX, y: b.frame.midY), count: 1, right: false)
                times.append(Live.now() - t)
            }
            _ = await Live.wait(upTo: 2) { Self.display(await Live.mac.snapshot()).contains("13") }
            snap = await Live.mac.snapshot()
            Live.note("Calculator after 8 + 5 = by real clicks at \(snap.windowFrame): display \(Self.display(snap)); click times \(times.map(Live.ms))")
            #expect(Self.display(snap).contains("13"))

            if !wasRunning || ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_QUIT_CALCULATOR"] != nil { await Live.quit(bundle) }
        }
    }
}
