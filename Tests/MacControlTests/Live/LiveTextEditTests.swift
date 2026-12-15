import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

extension LiveChecks {
    @Suite struct LiveTextEdit {
        static let bundle = "com.apple.TextEdit"
        static let fileName = "supersonic typing check.txt"
        static let paragraph = "SuperSonic typed this by itself, quickly.\nSecond line: an emoji 🚀, a family 👨‍👩‍👧, accents café naïve Zürich, quotes “so” and a tab\there."

        /// The text area of our own document, but only while that document is the window in front.
        static func ourTextArea() async -> ScreenElement? {
            let snap = await Live.mac.snapshot()
            guard snap.bundleID == bundle, snap.windowTitle.contains("supersonic typing check") else { return nil }
            return snap.elements.first { $0.role == "text area" }
        }

        @Test func textEditTypeAndReadBack() async throws {
            let before = FrontApps.current()
            let file = try Live.scratch().appendingPathComponent(Self.fileName)
            try Data().write(to: file)
            try await Live.open([file], in: "/System/Applications/TextEdit.app")
            #expect(await Live.wait { await Self.ourTextArea() != nil }, "our document did not come to the front")
            if let pid = FrontApps.current()?.pid, let area = await Self.ourTextArea() {
                do {
                    try await Self.exercise(area)
                } catch {
                    Issue.record("\(error)")
                }
                await Live.pause(0.3)
                let closed = await Live.closeWindow(of: pid, titled: "supersonic typing check")
                await Live.pause(0.5)
                let left = await Live.windowTitles(of: pid).filter { $0.contains("supersonic typing check") }.count
                Live.note("TextEdit: closed our window \(closed); windows left with our title: \(left)")
                #expect(left == 0)
            }
            try? FileManager.default.removeItem(at: file)
            await Live.restoreFront(before)
        }

        static func emptied(_ area: ScreenElement) async throws -> Bool {
            try await Live.mac.key("cmd+a")
            try await Live.mac.key("delete")
            return await Live.wait(upTo: 2) { await Live.fullValue(of: area) == "" }
        }

        static func exercise(_ area: ScreenElement) async throws {
            let snap = await Live.timedSnapshot("TextEdit (new document)")
            Live.dump(snap, first: 30)

            // Focus, then type, checking first that our document is still the one in front.
            try await Live.mac.focus(area)
            guard await ourTextArea() != nil else { Issue.record("lost the front before typing"); return }
            var t = Live.now()
            try await Live.mac.type(paragraph)
            let typed = Live.now() - t
            t = Live.now()
            let arrived = await Live.wait(upTo: 3) { await Live.fullValue(of: area) == paragraph }
            let settle = Live.now() - t
            let got = await Live.fullValue(of: area) ?? ""
            Live.note("TextEdit type: \(paragraph.count) characters posted in \(Live.ms(typed)), all there \(Live.ms(settle)) later; exact match \(arrived)")
            if !arrived { Live.note("  wanted \(paragraph.debugDescription)"); Live.note("  got    \(got.debugDescription)") }
            #expect(got == paragraph)

            // Keys: select all and delete leaves nothing.
            guard await ourTextArea() != nil else { Issue.record("lost the front before keys"); return }
            let empty = try await emptied(area)
            Live.note("TextEdit keys: cmd+a then delete emptied the document: \(empty)")
            #expect(empty, "cmd+a then delete did not empty the document")

            // A long run, to see whether anything is dropped or reordered at speed.
            // (Twenty UTF-16 units per event. One per event was tried too: twenty times slower,
            // 10.7 s for this text, and it lost characters.)
            let long = (1...60).map { "Line \($0): the quick brown fox jumps over the lazy dog. " }.joined()
            guard await ourTextArea() != nil else { Issue.record("lost the front before the long run"); return }
            t = Live.now()
            try await Live.mac.type(long)
            let posted = Live.now() - t
            t = Live.now()
            let ok = await Live.wait(upTo: 6) { await Live.fullValue(of: area) == long }
            Live.note("TextEdit long run: \(long.count) characters posted in \(Live.ms(posted)), all there \(Live.ms(Live.now() - t)) later; exact match \(ok)")
            #expect(ok)
            _ = try await emptied(area)

            // The other way to put text in: through Accessibility, as one insertion.
            t = Live.now()
            let inserted = await Live.onQueue { () -> Bool in
                guard let node = Live.mac.reader.handle(for: area)?.node else { return false }
                return node.set(kAXSelectedTextAttribute, paragraph as CFString)
            }
            let insertTime = Live.now() - t
            let same = await Live.fullValue(of: area) == paragraph
            Live.note("TextEdit insert through Accessibility: accepted \(inserted) in \(Live.ms(insertTime)); exact match \(same)")
            _ = try await emptied(area)
        }
    }
}
