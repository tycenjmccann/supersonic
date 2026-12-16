// Posts real mouse and keyboard events to the system, the same way hardware
// does. Events posted to one process instead are ignored by Chrome and most
// browsers, so everything goes to the system and lands on whatever is in front.
//
// The posting of events is adapted from Freefall (MIT License, Copyright (c)
// 2026 Freefall contributors): app/Sources/FreefallClient/EventPoster.swift.
// See THIRD-PARTY-NOTICES.md.
import CoreGraphics
import Foundation
import SuperSonicTypes

final class SystemEventSink: EventSink {
    /// A source with its own state: keys the user happens to hold do not leak into our events.
    private let source: CGEventSource?

    init() {
        source = CGEventSource(stateID: .privateState)
        source?.userData = InputWatcher.eventTag
        // By default the system swallows posted events for a moment after real input.
        source?.localEventsSuppressionInterval = 0
    }

    func post(_ event: InputEvent) throws {
        switch event {
        case .pause(let ms):
            if ms > 0 { usleep(useconds_t(ms) * 1000) }
        case .mouseMove(let p):
            try mouse(.mouseMoved, at: p, button: .left, click: 0)
        case .mouseDown(let p, let button, let click):
            try mouse(button == .left ? .leftMouseDown : .rightMouseDown, at: p, button: button, click: click)
        case .mouseUp(let p, let button, let click):
            try mouse(button == .left ? .leftMouseUp : .rightMouseUp, at: p, button: button, click: click)
        case .mouseDrag(let p, let button):
            try mouse(button == .left ? .leftMouseDragged : .rightMouseDragged, at: p, button: button, click: 1)
        case .key(let code, let down, let flags):
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { throw Self.failed }
            send(ev, flags: flags)
        case .text(let text, let down):
            guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { throw Self.failed }
            let units = Array(text.utf16)
            units.withUnsafeBufferPointer { ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
            send(ev, flags: 0)
        case .scroll(let dx, let dy):
            // The wheel counts the other way: a positive turn moves the content down.
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(-dy), wheel2: Int32(-dx), wheel3: 0)
            else { throw Self.failed }
            send(ev, flags: 0)
        }
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: MouseButton, click: Int) throws {
        guard let ev = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                               mouseButton: button == .left ? .left : .right)
        else { throw Self.failed }
        if click > 0 { ev.setIntegerValueField(.mouseEventClickState, value: Int64(click)) }
        send(ev, flags: 0)
    }

    private func send(_ ev: CGEvent, flags: UInt64) {
        ev.setIntegerValueField(.eventSourceUserData, value: InputWatcher.eventTag)
        // Set outright, so a modifier the user is holding does not turn a click into a Command-click.
        ev.flags = CGEventFlags(rawValue: flags)
        ev.post(tap: .cghidEventTap)
    }

    private static let failed = MacControlError("The Mac refused to create an input event")
}
