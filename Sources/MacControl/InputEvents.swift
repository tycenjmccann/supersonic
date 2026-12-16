// Mouse and keyboard input as plain values, and the plans that turn "click
// here" or "type this" into a run of them. Nothing here touches the Mac, so
// tests check the plans against a sink that only records.
import CoreGraphics
import Foundation

enum MouseButton: Equatable {
    case left, right
}

enum InputEvent: Equatable {
    case mouseMove(CGPoint)
    /// `click` is 1 for a first press, 2 for the second press of a double click.
    case mouseDown(CGPoint, MouseButton, click: Int)
    case mouseUp(CGPoint, MouseButton, click: Int)
    /// The pointer moves there with the button held down.
    case mouseDrag(CGPoint, MouseButton)
    /// A key by its place on the keyboard, with the modifier bits held at that moment.
    case key(code: UInt16, down: Bool, flags: UInt64)
    /// Text as text, whatever the keyboard layout.
    case text(String, down: Bool)
    /// Lines. Positive `dy` moves the content up (scrolls down), positive `dx` scrolls right.
    case scroll(dx: Int, dy: Int)
    /// Give the app this long to take in what came before.
    case pause(milliseconds: Int)
}

/// Where input goes. The real one posts to the system; tests record.
protocol EventSink: AnyObject {
    func post(_ event: InputEvent) throws
}

enum InputPlans {
    // MARK: Mouse

    /// Move there, let the app notice the pointer, then press and release `count` times.
    static func click(at point: CGPoint, count: Int, right: Bool) -> [InputEvent] {
        let button: MouseButton = right ? .right : .left
        var out: [InputEvent] = [.mouseMove(point), .pause(milliseconds: 20)]
        for n in 1...max(1, min(count, 3)) {
            if n > 1 { out.append(.pause(milliseconds: 40)) }
            out.append(.mouseDown(point, button, click: n))
            out.append(.pause(milliseconds: 15))
            out.append(.mouseUp(point, button, click: n))
        }
        return out
    }

    /// The most lines one call scrolls. More than a screenful of screens is a mistake, not a wish.
    static let mostLines = 200

    /// Scroll in steps of a few lines: one huge step is clamped by some apps.
    static func scroll(dx: Int, dy: Int, at point: CGPoint?) -> [InputEvent] {
        var out: [InputEvent] = []
        if let point { out += [.mouseMove(point), .pause(milliseconds: 15)] }
        var restX = max(-mostLines, min(mostLines, dx))
        var restY = max(-mostLines, min(mostLines, dy))
        let step = 5
        var steps = 0
        while restX != 0 || restY != 0, steps <= mostLines {
            steps += 1
            let x = max(-step, min(step, restX))
            let y = max(-step, min(step, restY))
            if !out.isEmpty, case .scroll = out[out.count - 1] { out.append(.pause(milliseconds: 4)) }
            out.append(.scroll(dx: x, dy: y))
            restX -= x
            restY -= y
        }
        return out
    }

    // MARK: Keys

    /// Modifiers down in order, the key down and up, modifiers up in reverse:
    /// what a hand does. Each event carries the modifier bits held at that moment.
    static func combo(modifiers: [Modifier], keyCode: UInt16, extraFlags: UInt64 = 0) -> [InputEvent] {
        var out: [InputEvent] = []
        var flags: UInt64 = 0
        for m in modifiers {
            flags |= m.flag
            out.append(.key(code: m.keyCode, down: true, flags: flags))
        }
        out.append(.key(code: keyCode, down: true, flags: flags | extraFlags))
        out.append(.key(code: keyCode, down: false, flags: flags | extraFlags))
        for m in modifiers.reversed() {
            flags &= ~m.flag
            out.append(.key(code: m.keyCode, down: false, flags: flags))
        }
        return out
    }

    // MARK: Typing

    /// UTF-16 units one key event carries. The system takes at most 20.
    static let unitsPerEvent = 20

    /// Text as key events: runs of characters as text (so the layout does not matter),
    /// line breaks as Return and tabs as Tab (so apps treat them as the keys they are).
    /// A character is never split across two events, or an emoji would arrive in halves.
    static func typing(_ text: String, unitsPerEvent: Int = InputPlans.unitsPerEvent, pauseEvery: Int = 1) -> [InputEvent] {
        var out: [InputEvent] = []
        var chunk = ""
        var units = 0
        var sent = 0
        func flush() {
            guard !chunk.isEmpty else { return }
            out.append(.text(chunk, down: true))
            out.append(.text(chunk, down: false))
            chunk = ""
            units = 0
            sent += 1
            if sent % max(1, pauseEvery) == 0 { out.append(.pause(milliseconds: 2)) }
        }
        func press(_ code: UInt16) {
            flush()
            out.append(.key(code: code, down: true, flags: 0))
            out.append(.key(code: code, down: false, flags: 0))
            out.append(.pause(milliseconds: 2))
        }
        for ch in text {
            switch ch {
            case "\n", "\r", "\r\n", "\u{2028}", "\u{2029}":
                press(KeyCodes.returnKey)
            case "\t":
                press(KeyCodes.tab)
            default:
                let n = ch.utf16.count
                if units + n > unitsPerEvent { flush() }
                chunk.append(ch)
                units += n
            }
        }
        flush()
        return out
    }
}
