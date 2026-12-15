import CoreGraphics
import SuperSonicTypes
import Testing
@testable import MacControl

@Suite struct KeyComboTests {
    @Test(arguments: [
        ("return", [Modifier](), KeyCombo.Key.named("return")),
        ("Return", [], .named("return")),
        ("enter", [], .named("return")),
        ("escape", [], .named("escape")),
        ("esc", [], .named("escape")),
        ("tab", [], .named("tab")),
        ("space", [], .named("space")),
        ("f5", [], .named("f5")),
        ("left", [], .named("left")),
        ("up", [], .named("up")),
        ("down arrow", [], .named("down")),
        ("page down", [], .named("pagedown")),
        ("delete", [], .named("delete")),
        ("backspace", [], .named("delete")),
        ("cmd+a", [.command], .character("a")),
        ("Cmd+A", [.command], .character("a")),
        ("command+a", [.command], .character("a")),
        ("cmd + a", [.command], .character("a")),
        ("⌘A", [.command], .character("a")),
        ("cmd+shift+t", [.command, .shift], .character("t")),
        ("command shift t", [.command, .shift], .character("t")),
        ("ctrl+left", [.control], .named("left")),
        ("ctrl-left", [.control], .named("left")),
        ("control+option+f5", [.control, .option], .named("f5")),
        ("alt+tab", [.option], .named("tab")),
        ("shift tab", [.shift], .named("tab")),
        ("cmd+-", [.command], .character("-")),
        ("cmd++", [.command], .character("+")),
        ("cmd+plus", [.command], .character("=")),
        ("cmd+,", [.command], .character(",")),
        ("cmd+comma", [.command], .character(",")),
        ("cmd+[", [.command], .character("[")),
        ("7", [], .character("7")),
    ])
    func reads(text: String, modifiers: [Modifier], key: KeyCombo.Key) throws {
        #expect(try KeyCombo.parse(text) == KeyCombo(modifiers: modifiers, key: key))
    }

    @Test(arguments: ["", "   ", "cmd", "cmd+shift", "cmd+banana", "a+b", "hello"])
    func refusesWithAPlainMessage(text: String) {
        #expect(throws: MacControlError.self) { try KeyCombo.parse(text) }
    }

    @Test func saysWhichPartItDoesNotKnow() {
        #expect { try KeyCombo.parse("cmd+banana") } throws: { "\($0)" == "'banana' is not a key I know" }
    }

    @Test func aModifierNamedTwiceIsHeldOnce() throws {
        #expect(try KeyCombo.parse("cmd+command+a").modifiers == [.command])
    }

    /// A French keyboard: "a" and "q" swap places, and digits need Shift.
    static func azerty(_ ch: Character) -> KeyboardLayout.Stroke? {
        switch ch {
        case "a": return .init(code: 12, shift: false)
        case "q": return .init(code: 0, shift: false)
        case "1": return .init(code: 18, shift: true)
        default: return nil
        }
    }

    @Test func lettersFollowTheKeyboardLayout() throws {
        let events = try KeyCombo.parse("cmd+a").events(layout: Self.azerty)
        // On this layout "a" is where a US keyboard has "q". Sending the US place would be Command-Q.
        #expect(events == [
            .key(code: 55, down: true, flags: 0x10_0000),
            .key(code: 12, down: true, flags: 0x10_0000),
            .key(code: 12, down: false, flags: 0x10_0000),
            .key(code: 55, down: false, flags: 0),
        ])
    }

    @Test func aCharacterThatNeedsShiftGetsIt() throws {
        let events = try KeyCombo.parse("cmd+1").events(layout: Self.azerty)
        #expect(events.first == .key(code: 55, down: true, flags: 0x10_0000))
        #expect(events.contains(.key(code: 56, down: true, flags: 0x12_0000)))
        #expect(events.contains(.key(code: 18, down: true, flags: 0x12_0000)))
        #expect(events.last == .key(code: 55, down: false, flags: 0))
    }

    @Test func aKeyTheKeyboardDoesNotHaveIsAnError() {
        #expect { try KeyCombo.parse("cmd+ß").events(layout: Self.azerty) } throws: { "\($0)".contains("ß") }
    }

    @Test func modifiersGoDownInOrderAndComeUpInReverse() throws {
        let events = try KeyCombo.parse("cmd+shift+t").events(layout: KeyboardLayout.ansiStroke)
        #expect(events == [
            .key(code: 55, down: true, flags: 0x10_0000),
            .key(code: 56, down: true, flags: 0x12_0000),
            .key(code: 17, down: true, flags: 0x12_0000),
            .key(code: 17, down: false, flags: 0x12_0000),
            .key(code: 56, down: false, flags: 0x10_0000),
            .key(code: 55, down: false, flags: 0),
        ])
    }

    @Test func namedKeysHaveFixedPlaces() throws {
        #expect(try KeyCombo.parse("return").events(layout: { _ in nil }) == [.key(code: 36, down: true, flags: 0), .key(code: 36, down: false, flags: 0)])
        #expect(try KeyCombo.parse("escape").events(layout: { _ in nil }).first == .key(code: 53, down: true, flags: 0))
        #expect(try KeyCombo.parse("space").events(layout: { _ in nil }).first == .key(code: 49, down: true, flags: 0))
        #expect(try KeyCombo.parse("f5").events(layout: { _ in nil }).first == .key(code: 96, down: true, flags: 0x80_0000))
        // Arrows carry the bits a real keyboard sets for them.
        #expect(try KeyCombo.parse("ctrl+left").events(layout: { _ in nil })[1] == .key(code: 123, down: true, flags: 0x4_0000 | 0xA0_0000))
    }

    @Test func theUSLayoutIsTheFallback() {
        #expect(KeyboardLayout.ansiStroke(for: "a") == .init(code: 0, shift: false))
        #expect(KeyboardLayout.ansiStroke(for: "?") == .init(code: 44, shift: true))
        #expect(KeyboardLayout.ansiStroke(for: "é") == nil)
    }
}

@Suite struct TypingPlanTests {
    /// The text the events would produce, with Return as a line break and Tab as a tab.
    func typed(_ events: [InputEvent]) -> String {
        var out = ""
        for e in events {
            switch e {
            case .text(let s, down: true): out += s
            case .key(code: KeyCodes.returnKey, down: true, _): out += "\n"
            case .key(code: KeyCodes.tab, down: true, _): out += "\t"
            default: break
            }
        }
        return out
    }

    @Test func everyCharacterArrivesInOrder() {
        let text = "Hello, wörld — “quotes” and 日本語.\nSecond line\twith a tab and 🚀👨‍👩‍👧."
        #expect(typed(InputPlans.typing(text)) == text)
    }

    @Test func lineBreaksAreTheReturnKeyAndTabsTheTabKey() {
        let events = InputPlans.typing("a\nb\tc").filter { if case .pause = $0 { return false } else { return true } }
        #expect(events == [
            .text("a", down: true), .text("a", down: false),
            .key(code: 36, down: true, flags: 0), .key(code: 36, down: false, flags: 0),
            .text("b", down: true), .text("b", down: false),
            .key(code: 48, down: true, flags: 0), .key(code: 48, down: false, flags: 0),
            .text("c", down: true), .text("c", down: false),
        ])
    }

    @Test func aWindowsLineBreakIsOneReturn() {
        let returns = InputPlans.typing("a\r\nb").filter { $0 == .key(code: 36, down: true, flags: 0) }
        #expect(returns.count == 1)
    }

    @Test func noEventCarriesMoreThanTheSystemTakes() {
        let text = String(repeating: "abcdefghij", count: 30) + String(repeating: "🚀", count: 30)
        for case .text(let chunk, _) in InputPlans.typing(text) {
            #expect(chunk.utf16.count <= 20)
        }
    }

    @Test func anEmojiIsNeverSplitAcrossTwoEvents() {
        // 19 letters, then a family emoji of 8 UTF-16 units: it must start a new event, whole.
        let family = "👨‍👩‍👧"
        let chunks = InputPlans.typing(String(repeating: "x", count: 19) + family).compactMap { e -> String? in
            if case .text(let s, down: true) = e { return s } else { return nil }
        }
        #expect(chunks == [String(repeating: "x", count: 19), family])
    }

    @Test func everyKeyThatGoesDownComesUp() {
        var down = 0, up = 0
        for e in InputPlans.typing("ab\ncd 🚀") {
            switch e {
            case .text(_, let d): if d { down += 1 } else { up += 1 }
            case .key(_, let d, _): if d { down += 1 } else { up += 1 }
            default: break
            }
        }
        #expect(down == up && down > 0)
    }

    @Test func nothingToTypeIsNoEvents() {
        #expect(InputPlans.typing("").isEmpty)
    }
}

@Suite struct PointerPlanTests {
    let p = CGPoint(x: -1200, y: -300)

    @Test func aClickMovesThereThenPressesAndReleases() {
        let events = InputPlans.click(at: p, count: 1, right: false).filter { if case .pause = $0 { return false } else { return true } }
        #expect(events == [.mouseMove(p), .mouseDown(p, .left, click: 1), .mouseUp(p, .left, click: 1)])
    }

    @Test func aDoubleClickCountsItsPresses() {
        let events = InputPlans.click(at: p, count: 2, right: false).filter { if case .pause = $0 { return false } else { return true } }
        #expect(events == [
            .mouseMove(p), .mouseDown(p, .left, click: 1), .mouseUp(p, .left, click: 1),
            .mouseDown(p, .left, click: 2), .mouseUp(p, .left, click: 2),
        ])
    }

    @Test func aRightClickUsesTheRightButton() {
        let events = InputPlans.click(at: p, count: 1, right: true)
        #expect(events.contains(.mouseDown(p, .right, click: 1)))
        #expect(!events.contains(.mouseDown(p, .left, click: 1)))
    }

    @Test func aSillyCountStillClicksOnce() {
        #expect(InputPlans.click(at: p, count: 0, right: false).contains(.mouseDown(p, .left, click: 1)))
        #expect(!InputPlans.click(at: p, count: 99, right: false).contains(.mouseDown(p, .left, click: 4)))
    }

    @Test func scrollingAddsUpToWhatWasAsked() {
        var dx = 0, dy = 0
        for case .scroll(let x, let y) in InputPlans.scroll(dx: -7, dy: 23, at: nil) {
            #expect(abs(x) <= 5 && abs(y) <= 5)
            dx += x
            dy += y
        }
        #expect(dx == -7 && dy == 23)
    }

    @Test func scrollingAtAPointMovesThereFirst() {
        #expect(InputPlans.scroll(dx: 0, dy: 3, at: p).first == .mouseMove(p))
        #expect(InputPlans.scroll(dx: 0, dy: 3, at: nil).first == .scroll(dx: 0, dy: 3))
    }

    @Test func anAbsurdScrollIsCutToSomethingSane() {
        var dy = 0
        for case .scroll(_, let y) in InputPlans.scroll(dx: 0, dy: 1_000_000, at: nil) { dy += y }
        #expect(dy == 200)
        var dx = 0
        for case .scroll(let x, _) in InputPlans.scroll(dx: -5_000, dy: 0, at: nil) { dx += x }
        #expect(dx == -200)
    }

    @Test func scrollingByNothingIsNoEvents() {
        #expect(InputPlans.scroll(dx: 0, dy: 0, at: nil).isEmpty)
    }
}
