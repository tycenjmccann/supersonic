import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

/// A search, a press and a real click in an app whose every answer is known: FixtureApp, the
/// small test app of the Freefall project (MIT licensed, https://github.com/walidboulanouar/freefall).
/// Build it there and give the path of the built app in SUPERSONIC_FIXTURE_APP. Without it this
/// check says that it was skipped and does nothing.
extension LiveChecks {
    @Suite struct LiveFixtureApp {
        /// FixtureApp's own bundle id.
        static let bundle = "ai.freefall.fixture"

        /// The fixture app's window, but only while it is the one in front.
        static func ours() async -> ScreenSnapshot? {
            let snap = await Live.mac.snapshot()
            return snap.bundleID == bundle ? snap : nil
        }

        @Test func fixtureAppSearchAndOpenAResult() async throws {
            guard let path = ProcessInfo.processInfo.environment["SUPERSONIC_FIXTURE_APP"], FileManager.default.fileExists(atPath: path) else {
                Live.note("FixtureApp: skipped, SUPERSONIC_FIXTURE_APP is not set")
                return
            }
            let before = FrontApps.current()
            let wasRunning = Live.isRunning(Self.bundle)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.environment = ["FIXTURE_ACTIVATE": "1"]
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config)
            #expect(await Live.wait { await Self.ours() != nil }, "FixtureApp did not come to the front")
            do {
                try await Self.exercise()
            } catch {
                Issue.record("\(error)")
            }
            if !wasRunning { await Live.quit(Self.bundle) }
            await Live.restoreFront(before)
        }

        static func exercise() async throws {
            await Live.pause(0.3)
            var snap = await Live.timedSnapshot("FixtureApp")
            Live.dump(snap, first: 30)
            guard snap.bundleID == bundle else { Issue.record("lost the front"); return }
            let field = try #require(snap.elements.first { $0.canType }, "no field to type into")
            let search = try #require(snap.elements.first { $0.role == "button" && $0.label == "Search" }, "no Search button")

            var t = Live.now()
            try await Live.mac.focus(field)
            let focusTime = Live.now() - t
            guard await ours() != nil else { Issue.record("lost the front before typing"); return }
            t = Live.now()
            try await Live.mac.type("kayak 🛶")
            let typeTime = Live.now() - t
            let typed = await Live.wait(upTo: 2) { await ours()?.elements.first { $0.canType }?.value == "kayak 🛶" }
            Live.note("FixtureApp: focus \(Live.ms(focusTime)), type \(Live.ms(typeTime)); field reads back 'kayak 🛶': \(typed)")
            #expect(typed)

            t = Live.now()
            try await Live.mac.press(search)
            let pressTime = Live.now() - t
            let listed = await Live.wait(upTo: 2) { await ours()?.elements.contains { $0.label == "kayak 🛶 result 2" } ?? false }
            snap = await ours() ?? snap
            Live.note("FixtureApp: pressed Search in \(Live.ms(pressTime)); results listed: \(listed)")
            for e in snap.elements where e.label.contains("result") || e.label.contains("Results") { Live.note("  " + Live.describe(e)) }
            #expect(listed)

            // "Open the second result."
            let second = try #require(snap.elements.first { $0.label == "kayak 🛶 result 2" && $0.canPress }, "the second result cannot be pressed")
            t = Live.now()
            try await Live.mac.press(second)
            let openTime = Live.now() - t
            let opened = await Live.wait(upTo: 2) { await ours()?.elements.contains { $0.label == "Opened kayak 🛶 result 2" } ?? false }
            Live.note("FixtureApp: pressed the second result in \(Live.ms(openTime)); app says it opened: \(opened)")
            #expect(opened)

            // The same with the real mouse on the third.
            snap = await ours() ?? snap
            let third = try #require(snap.elements.first { $0.label == "kayak 🛶 result 3" })
            try await Live.mac.click(at: CGPoint(x: third.frame.midX, y: third.frame.midY), count: 1, right: false)
            let clicked = await Live.wait(upTo: 2) { await ours()?.elements.contains { $0.label == "Opened kayak 🛶 result 3" } ?? false }
            Live.note("FixtureApp: real click on the third result; app says it opened: \(clicked)")
            #expect(clicked)

            // Keys reach it: Tab away and back does no harm, Return in the field searches again.
            try await Live.mac.focus(field)
            try await Live.mac.key("cmd+a")
            try await Live.mac.type("canoe")
            try await Live.mac.key("return")
            let again = await Live.wait(upTo: 2) { await ours()?.elements.contains { $0.label == "Results for canoe" } ?? false }
            Live.note("FixtureApp: cmd+a, type, return searched again: \(again)")
            #expect(again)
        }
    }
}
