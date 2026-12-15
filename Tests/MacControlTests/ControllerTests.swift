import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

/// Records what would have been posted, and can be told to fail or to cancel part-way.
final class RecordingSink: EventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [InputEvent] = []
    /// Refuse the event with this number (counting from 0).
    var failAt: Int?
    /// Called after each event is recorded, with how many there are so far.
    var afterEach: ((Int) -> Void)?

    var events: [InputEvent] { lock.withLock { log } }
    /// Without the waits, which no test cares about.
    var actions: [InputEvent] { events.filter { if case .pause = $0 { return false } else { return true } } }

    func post(_ event: InputEvent) throws {
        let count = lock.withLock { () -> Int in
            log.append(event)
            return log.count
        }
        if let failAt, count - 1 == failAt {
            // Refused once: what comes after (the letting go) goes through.
            lock.withLock { _ = log.removeLast() }
            self.failAt = nil
            throw MacControlError("refused")
        }
        afterEach?(count)
    }
}

@Suite struct ControllerTests {
    /// A desk with four displays: a Retina main one, and three plain ones to the left of it and above.
    static let displays = [
        DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1496, height: 967), scale: 2),
        DisplayInfo(id: 3, frame: CGRect(x: -2604, y: -1080, width: 1920, height: 1080), scale: 1),
        DisplayInfo(id: 4, frame: CGRect(x: -684, y: -1080, width: 1920, height: 1080), scale: 1),
        DisplayInfo(id: 5, frame: CGRect(x: -4524, y: -1080, width: 1920, height: 1080), scale: 1),
    ]

    func controller(_ sink: RecordingSink, trusted: Bool = true) -> MacController {
        MacController(sink: sink, trusted: { trusted }, displays: { Self.displays }, layout: KeyboardLayout.ansiStroke)
    }

    @Test func withoutPermissionNothingIsPostedAndTheErrorSaysWhy() async {
        let sink = RecordingSink()
        let mac = controller(sink, trusted: false)
        #expect(mac.permissions.accessibility == false)
        let button = ScreenElement(id: "e1", role: "button", label: "Send", frame: rect(10, 10))
        let calls: [() async throws -> Void] = [
            { try await mac.click(at: CGPoint(x: 5, y: 5), count: 1, right: false) },
            { try await mac.type("hello") },
            { try await mac.key("return") },
            { try await mac.scroll(dx: 0, dy: 3, at: nil) },
            { try await mac.press(button) },
            { try await mac.focus(button) },
        ]
        for call in calls {
            await #expect { try await call() } throws: { "\($0)" == "Accessibility permission is off" }
        }
        #expect(sink.events.isEmpty)
    }

    @Test func permissionsFollowTheMac() {
        #expect(controller(RecordingSink(), trusted: true).permissions.accessibility)
    }

    @Test func aClickGoesWhereItWasAsked() async throws {
        let sink = RecordingSink()
        let p = CGPoint(x: 700, y: 400)
        try await controller(sink).click(at: p, count: 2, right: false)
        #expect(sink.actions == [
            .mouseMove(p), .mouseDown(p, .left, click: 1), .mouseUp(p, .left, click: 1),
            .mouseDown(p, .left, click: 2), .mouseUp(p, .left, click: 2),
        ])
    }

    @Test func displaysToTheLeftAndAboveHaveNegativeCoordinatesAndAreFine() async throws {
        let sink = RecordingSink()
        let p = CGPoint(x: -4000, y: -500)
        try await controller(sink).click(at: p, count: 1, right: true)
        #expect(sink.actions.contains(.mouseDown(p, .right, click: 1)))
    }

    @Test func aPointOnNoDisplayIsRefused() async {
        let sink = RecordingSink()
        let mac = controller(sink)
        // Below the left-hand displays and left of the main one: a hole in the arrangement.
        await #expect { try await mac.click(at: CGPoint(x: -1000, y: 500), count: 1, right: false) } throws: { "\($0)" == "That point is off the screen" }
        await #expect { try await mac.scroll(dx: 0, dy: 1, at: CGPoint(x: 99_999, y: 0)) } throws: { "\($0)" == "That point is off the screen" }
        #expect(sink.events.isEmpty)
    }

    @Test func aKeyComboIsPostedWhole() async throws {
        let sink = RecordingSink()
        try await controller(sink).key("cmd+shift+t")
        #expect(sink.actions.count == 6)
        #expect(sink.actions[2] == .key(code: 17, down: true, flags: 0x12_0000))
        #expect(sink.actions.last == .key(code: 55, down: false, flags: 0))
    }

    @Test func anUnknownKeyPostsNothing() async {
        let sink = RecordingSink()
        let mac = controller(sink)
        await #expect(throws: MacControlError.self) { try await mac.key("cmd+banana") }
        #expect(sink.events.isEmpty)
    }

    @Test func typingPostsTheText() async throws {
        let sink = RecordingSink()
        try await controller(sink).type("hi\nthere 🚀")
        let text = sink.actions.compactMap { e -> String? in
            switch e {
            case .text(let s, down: true): return s
            case .key(code: 36, down: true, _): return "\n"
            default: return nil
            }
        }.joined()
        #expect(text == "hi\nthere 🚀")
    }

    @Test func typingNothingPostsNothing() async throws {
        let sink = RecordingSink()
        try await controller(sink).type("")
        #expect(sink.events.isEmpty)
    }

    @Test func scrollingDownIsPositive() async throws {
        let sink = RecordingSink()
        try await controller(sink).scroll(dx: 0, dy: 4, at: CGPoint(x: 100, y: 100))
        #expect(sink.actions == [.mouseMove(CGPoint(x: 100, y: 100)), .scroll(dx: 0, dy: 4)])
    }

    @Test func whenTheMacRefusesAnEventHeldKeysAreLetGo() async {
        let sink = RecordingSink()
        sink.failAt = 2  // Command and Shift are down; the "t" is refused.
        let mac = controller(sink)
        await #expect(throws: MacControlError.self) { try await mac.key("cmd+shift+t") }
        #expect(sink.actions == [
            .key(code: 55, down: true, flags: 0x10_0000),
            .key(code: 56, down: true, flags: 0x12_0000),
            .key(code: 56, down: false, flags: 0),
            .key(code: 55, down: false, flags: 0),
        ])
    }

    @Test func aButtonLeftDownIsLetGoToo() async {
        let sink = RecordingSink()
        sink.failAt = 4  // move, pause, down, pause, then the release is refused once.
        let mac = controller(sink)
        let p = CGPoint(x: 10, y: 10)
        await #expect(throws: MacControlError.self) { try await mac.click(at: p, count: 1, right: false) }
        #expect(sink.actions.last == .mouseUp(p, .left, click: 1))
    }

    @Test func cancellingStopsALongRunBetweenKeysWithNothingHeld() async {
        let sink = RecordingSink()
        let mac = controller(sink)
        let long = String(repeating: "abcdefghij", count: 400)
        let task = Task { try await mac.type(long) }
        sink.afterEach = { count in if count == 9 { task.cancel() } }
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        let actions = sink.actions
        #expect(actions.count < 100)
        // It stopped after a release, not in the middle of a key press.
        if case .text(_, let down) = actions.last { #expect(!down) } else { Issue.record("did not stop on a key release") }
    }

    @Test func pressingSomethingNotOnScreenAnyMoreSaysSo() async {
        // An element this controller never listed, at a point no display has.
        let mac = controller(RecordingSink())
        let ghost = ScreenElement(id: "e9", role: "button", label: "Send", frame: CGRect(x: 99_000, y: 99_000, width: 10, height: 10))
        await #expect { try await mac.press(ghost) } throws: { "\($0)" == "That point is off the screen" }
    }
}

@Suite struct ErrorWordingTests {
    @Test func errorsArePlainWords() {
        #expect("\(MacControlError.accessibilityOff)" == "Accessibility permission is off")
        #expect("\(MacControlError.screenRecordingOff)" == "Screen Recording permission is off")
        #expect("\(MacControlError.windowClosed)" == "The window closed")
        #expect("\(MacControlError.noApp("Sned", closest: nil))" == "No app matches 'Sned'")
        #expect("\(MacControlError.noApp("Spotfy", closest: "Spotify"))" == "No app matches 'Spotfy'. The closest is 'Spotify'")
        #expect("\(MacControlError.appGone("Safari"))" == "Safari is no longer open")
    }

    @Test func thingsAreNamedTheWayTheyWereListed() {
        let named = ScreenElement(id: "e1", role: "button", label: "Send", frame: .zero)
        let unnamed = ScreenElement(id: "e2", role: "text field", label: "", frame: .zero)
        #expect("\(MacControlError.disabled(MacControlError.name(of: named)))" == "'Send' is disabled")
        #expect("\(MacControlError.covered(MacControlError.name(of: unnamed)))" == "The text field is covered by another window")
        #expect("\(MacControlError.gone(MacControlError.name(of: named)))" == "'Send' is no longer there")
    }
}
