// Which key types a character on the keyboard layout in use. Key codes are
// places, not letters: on a French keyboard the place that types "a" on a US
// one types "q", so "cmd+a" sent to a fixed code would be Command-Q.
//
// The reading of the layout is adapted from Freefall (MIT License, Copyright
// (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/KeyboardLayout.swift. See THIRD-PARTY-NOTICES.md.
import Carbon
import Foundation

final class KeyboardLayout: @unchecked Sendable {
    static let shared = KeyboardLayout()

    struct Stroke: Equatable {
        let code: UInt16
        let shift: Bool
    }

    private let lock = NSLock()
    private var table: [Character: Stroke] = [:]
    private var layoutID = ""
    /// When the layout was last looked at, and until when not to look again.
    private var nextLook: TimeInterval = 0

    /// The key (and whether Shift is needed) that types `ch` on the current layout,
    /// else on the US layout, else nil.
    func stroke(for ch: Character) -> Stroke? {
        refresh()
        lock.lock()
        let found = table[ch]
        lock.unlock()
        return found ?? Self.ansiStroke(for: ch)
    }

    static func ansiStroke(for ch: Character) -> Stroke? {
        if let code = KeyCodes.ansi[ch] { return Stroke(code: code, shift: false) }
        if let base = KeyCodes.ansiShifted[ch], let code = KeyCodes.ansi[base] { return Stroke(code: code, shift: true) }
        return nil
    }

    /// Re-reads the layout when the user has switched it. The system's input-source
    /// calls must run on the main thread (they stop the process elsewhere), so this
    /// hops there, and gives up after a moment if the main thread is busy: the last
    /// table read, or the US one, is then used.
    private func refresh() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let due = now >= nextLook
        // People switch layouts rarely: look at most every two seconds.
        if due { nextLook = now + 2 }
        lock.unlock()
        guard due else { return }
        let read: () -> Void = { [self] in
            guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return }
            let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
                Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
            } ?? ""
            lock.lock()
            let known = id == layoutID && !table.isEmpty
            lock.unlock()
            if known { return }
            let fresh = Self.table(for: source)
            lock.lock()
            layoutID = id
            table = fresh
            lock.unlock()
        }
        if Thread.isMainThread {
            read()
        } else {
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                read()
                done.signal()
            }
            if done.wait(timeout: .now() + 0.15) == .timedOut {
                // The main thread is not answering: do not pay this wait on every key press.
                lock.lock()
                nextLook = now + 10
                lock.unlock()
            }
        }
    }

    /// Every character one key press types, plain and with Shift.
    static func table(for source: TISInputSource) -> [Character: Stroke] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var out: [Character: Stroke] = [:]
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            let keyboard = UInt32(LMGetKbdType())
            // Plain first, so a character with a key of its own is never typed with Shift.
            for shift in [false, true] {
                let modifiers: UInt32 = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
                // Codes 65 to 92 are the number pad: "+" should be the key next to Delete, not that one.
                for code in UInt16(0)..<UInt16(128) where !(65...92).contains(code) {
                    var dead: UInt32 = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    var length = 0
                    let err = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers, keyboard,
                                             OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
                    guard err == noErr, length == 1, chars[0] >= 0x20, chars[0] != 0x7F else { continue }
                    let text = String(utf16CodeUnits: chars, count: length)
                    guard let ch = (shift ? text : text.lowercased()).first, out[ch] == nil else { continue }
                    out[ch] = Stroke(code: code, shift: shift)
                }
            }
        }
        return out
    }
}
