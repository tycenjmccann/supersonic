import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

/// Menus, in a TextEdit document of our own: the menu bar is listed, pressing "Edit"
/// opens it, its items come first in the next snapshot, and one can be pressed.
/// Menus are closed through Accessibility, never with a posted Esc.
extension LiveChecks {
    @Suite struct LiveMenus {
        static let title = "supersonic menu check"

        static func ours() async -> ScreenSnapshot? {
            let snap = await Live.mac.snapshot()
            return snap.bundleID == "com.apple.TextEdit" && snap.windowTitle.contains(title) ? snap : nil
        }

        /// Closes whatever menu the app has open.
        static func cancelMenus(_ pid: pid_t) async {
            await Live.onQueue {
                let app = AXElement.application(pid)
                for item in app.element(kAXMenuBarAttribute)?.elements(kAXChildrenAttribute) ?? [] where item.bool(kAXSelectedAttribute) == true {
                    _ = item.perform(kAXCancelAction)
                }
                // A right-click menu hangs from whatever was clicked: here, the text area in focus.
                for menu in app.element(kAXFocusedUIElementAttribute)?.elements(kAXChildrenAttribute) ?? [] where menu.role == "AXMenu" {
                    _ = menu.perform(kAXCancelAction)
                }
            }
        }

        @Test func menuBarAndContextMenus() async throws {
            let before = FrontApps.current()
            let file = try Live.scratch().appendingPathComponent(Self.title + ".txt")
            try Data("one two three".utf8).write(to: file)
            try await Live.open([file], in: "/System/Applications/TextEdit.app")
            #expect(await Live.wait { await Self.ours() != nil }, "our document did not come to the front")
            if let pid = FrontApps.current()?.pid, let snap = await Self.ours() {
                do {
                    try await Self.exercise(snap, pid: pid)
                } catch {
                    Issue.record("\(error)")
                }
                await Self.cancelMenus(pid)
                await Live.pause(0.3)
                await Live.closeWindow(of: pid, titled: Self.title)
            }
            try? FileManager.default.removeItem(at: file)
            await Live.restoreFront(before)
        }

        static func exercise(_ first: ScreenSnapshot, pid: pid_t) async throws {
            let edit = try #require(first.elements.first { $0.role == "menu" && $0.label == "Edit" }, "the Edit menu is not listed")
            #expect(first.elements.last?.role == "menu", "the menu bar is not at the end of the list")
            var t = Live.now()
            try await Live.mac.press(edit)
            let pressTime = Live.now() - t
            let opened = await Live.wait(upTo: 2) { await ours()?.elements.first?.role == "menu item" }
            t = Live.now()
            var snap = await Live.mac.snapshot()
            let snapTime = Live.now() - t
            let items = snap.elements.prefix { $0.role == "menu item" }
            Live.note("menus: pressed 'Edit' in \(Live.ms(pressTime)); open menu's items come first: \(opened); \(items.count) items, snapshot \(Live.ms(snapTime)): \(items.prefix(12).map { $0.label + ($0.enabled ? "" : " (off)") })")
            #expect(opened)
            #expect(snap.elements.contains { $0.role == "menu" && $0.label == "Edit" && $0.value == "open" }, "the Edit menu is not marked open")

            // Press an item of the open menu: Select All. The text area's selection is the proof.
            let selectAll = try #require(items.first { $0.label == "Select All" }, "no Select All item")
            try await Live.mac.press(selectAll)
            let selected = await Live.wait(upTo: 2) {
                guard let area = await ours()?.elements.first(where: { $0.role == "text area" }) else { return false }
                return await Live.onQueue { Live.mac.reader.handle(for: area)?.node.string(kAXSelectedTextAttribute) } == "one two three"
            }
            Live.note("menus: pressed 'Select All' in the open menu; all the text is selected: \(selected)")
            #expect(selected)
            #expect(await ours()?.elements.first?.role != "menu item", "the menu is still open after its item was pressed")

            // A right click opens a menu of its own; its items come first too.
            snap = await ours() ?? snap
            let area = try #require(snap.elements.first { $0.role == "text area" })
            try await Live.mac.click(at: CGPoint(x: area.frame.midX, y: area.frame.midY), count: 1, right: true)
            let context = await Live.wait(upTo: 2) { await Live.mac.snapshot().elements.first?.role == "menu item" }
            snap = await Live.mac.snapshot()
            let contextItems = snap.elements.prefix { $0.role == "menu item" }
            Live.note("menus: right click opened a menu whose items come first: \(context); \(contextItems.count) items: \(contextItems.prefix(8).map(\.label))")
            #expect(context)
            await cancelMenus(pid)
            let closed = await Live.wait(upTo: 2) { await Live.mac.snapshot().elements.first?.role != "menu item" }
            #expect(closed, "the right-click menu did not close")
        }
    }
}
