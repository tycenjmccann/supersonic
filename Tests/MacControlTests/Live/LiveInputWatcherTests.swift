import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import MacControl

/// The watcher on the real event stream: it must see a user's input, and must not
/// mistake SuperSonic's own input for it. Only pointer movement is posted here (a few
/// points, and back): a posted Esc would go to whatever app is in front.
extension LiveChecks {
    @Suite struct LiveInputWatcher {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock()
            private var activity: [InputWatcher.Activity] = []
            private var escapes = 0
            func add(_ a: InputWatcher.Activity) { lock.withLock { activity.append(a) } }
            func escape() { lock.withLock { escapes += 1 } }
            var all: [InputWatcher.Activity] { lock.withLock { activity } }
            var escapeCount: Int { lock.withLock { escapes } }
            func reset() { lock.withLock { activity = []; escapes = 0 } }
        }

        @Test func tellsOurInputFromTheUsers() async throws {
            let seen = Seen()
            let watcher = InputWatcher()
            watcher.onUserActivity = { seen.add($0) }
            watcher.onEscapeTwice = { seen.escape() }
            #expect(watcher.start(), "macOS refused the watcher: Accessibility permission is off")
            #expect(watcher.isRunning)
            await Live.pause(0.2)
            let here = CGEvent(source: nil)?.location ?? .zero

            // 1. Our own input: the controller moves the pointer 40 points and back. Tagged, so not reported.
            seen.reset()
            try await Live.mac.run { cancel in
                try Live.mac.post([.mouseMove(CGPoint(x: here.x + 40, y: here.y)), .pause(milliseconds: 30), .mouseMove(here)], cancel: cancel)
            }
            await Live.pause(0.3)
            let ownReported = seen.all
            Live.note("watcher: our own pointer move reported as the user's: \(ownReported)")
            // (A person who moves the mouse at that very moment is reported too: if so, run the check again.)

            // 2. The same movement without our tag stands in for the user's hand: reported.
            seen.reset()
            for point in [CGPoint(x: here.x + 40, y: here.y), here] {
                let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
                ev?.setDoubleValueField(.mouseEventDeltaX, value: 40)
                ev?.post(tap: .cghidEventTap)
                usleep(30_000)
            }
            let userReported = await Live.wait(upTo: 1) { seen.all.contains(.mouse) }
            Live.note("watcher: an untagged pointer move reported as the user's: \(userReported)")
            #expect(userReported, "the watcher did not see an untagged pointer move")
            #expect(ownReported.isEmpty, "the watcher took SuperSonic's own input for the user's")

            // 3. Esc twice, fed straight to the watcher as real key events (never posted to the system).
            seen.reset()
            let escape = { (tagged: Bool, repeating: Bool) -> CGEvent in
                let ev = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
                if tagged { ev.setIntegerValueField(.eventSourceUserData, value: InputWatcher.eventTag) }
                if repeating { ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
                return ev
            }
            watcher.handle(.keyDown, escape(true, false))
            watcher.handle(.keyDown, escape(true, false))
            #expect(seen.escapeCount == 0, "our own Esc presses counted")
            watcher.handle(.keyDown, escape(false, false))
            watcher.handle(.keyDown, escape(false, true))
            #expect(seen.escapeCount == 0, "a held Esc counted as two presses")
            watcher.handle(.keyDown, escape(false, false))
            Live.note("watcher: Esc, held, Esc -> stop signals: \(seen.escapeCount)")
            #expect(seen.escapeCount == 1)

            watcher.stop()
            #expect(!watcher.isRunning)
            // Stopped means stopped: nothing more is reported.
            seen.reset()
            let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + 40, y: here.y), mouseButton: .left)
            ev?.setDoubleValueField(.mouseEventDeltaX, value: 40)
            ev?.post(tap: .cghidEventTap)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: here, mouseButton: .left)?.post(tap: .cghidEventTap)
            await Live.pause(0.3)
            #expect(seen.all.isEmpty, "the watcher still reports after stop()")
            // And it starts again.
            #expect(watcher.start())
            watcher.stop()
            Live.note("watcher: stop is quiet, start works again; keyboard hidden from watchers right now: \(InputWatcher.keyboardIsHidden)")
        }
    }
}
