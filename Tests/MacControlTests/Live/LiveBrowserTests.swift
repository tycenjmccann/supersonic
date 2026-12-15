import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

/// Safari and Chrome: does a page's content show up, can it be pressed and typed into,
/// and does a link on example.com change the page. Works only in tabs it opens, and
/// closes only those.
extension LiveChecks {
    @Suite struct LiveBrowsers {
        static let page = """
        <!doctype html><html><head><meta charset="utf-8"><title>SuperSonic web check</title></head>
        <body style="font: 16px sans-serif; margin: 40px">
        <h1>SuperSonic web check</h1>
        <p>A paragraph of plain text.</p>
        <p><label for="name">Your name</label> <input id="name" type="text" placeholder="Type a name"></p>
        <p><input id="pw" type="password" aria-label="Secret" autocomplete="off"></p>
        <p><button id="go" onclick="document.getElementById('out').textContent='Hello ' + document.getElementById('name').value">Greet</button></p>
        <p id="out">Nobody greeted yet</p>
        <p><label><input type="checkbox" id="agree"> I agree</label></p>
        <p><select aria-label="Colour"><option>Red</option><option>Green</option></select></p>
        <p><a id="next" href="#second" onclick="document.title='Second page'">Go to second page</a></p>
        <p><textarea aria-label="Notes"></textarea></p>
        <div style="height: 3000px"></div>
        <p><a href="#bottom">A link far below the fold</a></p>
        </body></html>
        """
        /// Titles of the pages this check opens. Only tabs showing one of them are ever closed.
        static let ourTitles = ["SuperSonic web check", "Second page", "Example Domain", "IANA"]

        static func ours(_ bundle: String) async -> ScreenSnapshot? {
            let snap = await Live.mac.snapshot()
            guard snap.bundleID == bundle, ourTitles.contains(where: { snap.windowTitle.contains($0) }) else { return nil }
            return snap
        }

        static func webAccessFlag(_ pid: pid_t) async -> Bool? {
            await Live.onQueue { AXElement.application(pid).bool(WebAccess.enhanced) }
        }

        @Test func safari() async throws {
            let bundle = "com.apple.Safari"
            let before = FrontApps.current()
            let wasRunning = Live.isRunning(bundle)
            let file = try Live.scratch().appendingPathComponent("supersonic-web-check.html")
            try Data(Self.page.utf8).write(to: file)
            let open: (URL) async throws -> Void = { try await Live.open([$0], in: "/Applications/Safari.app") }
            await Self.exercise(bundle: bundle, name: "Safari", file: file, open: open)
            try? FileManager.default.removeItem(at: file)
            if !wasRunning {
                // Ours to quit only if nothing but our own tabs was ever in it.
                let left = await Live.onQueue { NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier }
                let titles = left == nil ? [] : await Live.windowTitles(of: left!)
                Live.note("Safari: other windows left before quitting (it was not running before this check): \(titles.count)")
                await Live.quit(bundle)
            }
            await Live.restoreFront(before)
        }

        @Test func chrome() async throws {
            let bundle = "com.google.Chrome"
            let binary = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
            guard FileManager.default.isExecutableFile(atPath: binary) else { Live.note("Chrome: not installed, skipped"); return }
            let before = FrontApps.current()
            let wasRunning = Live.isRunning(bundle)
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier
            let flagBefore = pid == nil ? nil : await Self.webAccessFlag(pid!)
            Live.note("Chrome: was running \(wasRunning); web content switch before the check: \(String(describing: flagBefore))")
            let file = try Live.scratch().appendingPathComponent("supersonic-web-check.html")
            try Data(Self.page.utf8).write(to: file)
            var first = true
            let open: (URL) async throws -> Void = { url in
                // Asking the running Chrome for a window of our own; later pages open as tabs in it.
                let task = Process()
                task.executableURL = URL(fileURLWithPath: binary)
                task.arguments = (first ? ["--new-window"] : []) + [url.absoluteString]
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                first = false
                try task.run()
            }
            await Self.exercise(bundle: bundle, name: "Chrome", file: file, open: open)
            try? FileManager.default.removeItem(at: file)
            // Leave the user's Chrome as it was found.
            if wasRunning, flagBefore != true || ProcessInfo.processInfo.environment["SUPERSONIC_SWITCH_OFF"] != nil, let pid {
                let restored = await Live.onQueue { () -> Bool in
                    let app = AXElement.application(pid)
                    app.set(WebAccess.enhanced, kCFBooleanFalse)
                    return app.bool(WebAccess.enhanced) == false
                }
                Live.note("Chrome: web content switch put back to off: \(restored)")
            }
            if !wasRunning { await Live.quit(bundle) }
            await Live.restoreFront(before)
        }

        /// Counts the pages a check opened, so that exactly that many are closed whatever happens.
        final class Opened { var count = 0 }

        static func exercise(bundle: String, name: String, file: URL, open: (URL) async throws -> Void) async {
            let pages = Opened()
            do {
                try await run(bundle: bundle, name: name, file: file, pages: pages, open: open)
            } catch {
                Issue.record("\(name): \(error)")
            }
            await cleanUp(bundle: bundle, name: name, opened: pages.count)
        }

        static func run(bundle: String, name: String, file: URL, pages: Opened, open: (URL) async throws -> Void) async throws {
            do {
                // 1. Our own page, first without asking the browser for its web content, then with.
                //    (Safari is never asked: the two readings of it are the same thing twice.)
                await Live.onQueue { Live.mac.reader.allowWebAccess = { _ in false }; Live.mac.reader.forgetContacts() }
                try await open(file)
                pages.count += 1
                guard await Live.wait(upTo: 8, { await ours(bundle) != nil }) else { Issue.record("\(name): our page did not come to the front"); return }
                await Live.pause(0.8)
                var snap = await Live.mac.snapshot()
                let plain = snap.elements.filter { ["link", "text field", "checkbox", "heading", "password field", "text area"].contains($0.role) }.count
                Live.note("\(name) without the switch: \(snap.elements.count) elements, \(plain) of them page content (\(Live.census(snap)))")

                await Live.onQueue { Live.mac.reader.allowWebAccess = { $0 == bundle }; Live.mac.reader.forgetContacts() }
                var t = Live.now()
                snap = await Live.mac.snapshot()
                let stats = await Live.readerStats()
                Live.note("\(name) first contact: snapshot took \(Live.ms(Live.now() - t)) (of which \(Live.ms(stats.waitedForPage)) waiting for the page), switch flipped now: \(stats.firstContact), \(snap.elements.count) elements")
                snap = await Live.timedSnapshot("\(name) (own page)")
                Live.dump(snap, first: 40)
                guard snap.bundleID == bundle else { Issue.record("\(name): lost the front"); return }

                let has: (String, String) -> Bool = { role, label in snap.elements.contains { $0.role == role && $0.label == label } }
                #expect(has("heading", "SuperSonic web check"), "\(name): no heading")
                #expect(has("button", "Greet"), "\(name): no Greet button")
                #expect(has("link", "Go to second page"), "\(name): no link")
                #expect(has("checkbox", "I agree"), "\(name): no checkbox")
                #expect(snap.elements.contains { $0.canType && ($0.label == "Your name" || $0.label == "Type a name") }, "\(name): no name field")
                #expect(snap.elements.contains { $0.role == "password field" }, "\(name): no password field")
                // The field is left empty on purpose: a browser offers to save any password it sees typed.
                // That a password field's content never comes back is checked offline, on a made-up tree.
                #expect(!has("link", "A link far below the fold"), "\(name): listed a link that is scrolled out of sight")
                let secret = snap.elements.first { $0.role == "password field" }
                Live.note("\(name): password field listed as \(secret.map(Live.describe) ?? "nothing")")

                // 2. Type into the field, press the button, read the result.
                if let field = snap.elements.first(where: { $0.canType && ($0.label == "Your name" || $0.label == "Type a name") }),
                   let greet = snap.elements.first(where: { $0.role == "button" && $0.label == "Greet" }) {
                    t = Live.now()
                    try await Live.mac.focus(field)
                    let focusTime = Live.now() - t
                    if await ours(bundle) != nil {
                        t = Live.now()
                        try await Live.mac.type("Ada 🚀 Lovelace")
                        let typeTime = Live.now() - t
                        let typed = await Live.wait(upTo: 2) { await ours(bundle)?.elements.contains { $0.canType && $0.value == "Ada 🚀 Lovelace" } ?? false }
                        t = Live.now()
                        try await Live.mac.press(greet)
                        let pressTime = Live.now() - t
                        let greeted = await Live.wait(upTo: 2) { await ours(bundle)?.elements.contains { $0.label == "Hello Ada 🚀 Lovelace" } ?? false }
                        Live.note("\(name): focus \(Live.ms(focusTime)), type \(Live.ms(typeTime)), field reads back: \(typed); pressed Greet in \(Live.ms(pressTime)), page says hello: \(greeted)")
                        #expect(typed, "\(name): typing did not arrive")
                        #expect(greeted, "\(name): the button did nothing")
                    }
                }
                if let box = await ours(bundle)?.elements.first(where: { $0.role == "checkbox" && $0.label == "I agree" }) {
                    try await Live.mac.press(box)
                    let on = await Live.wait(upTo: 2) { await ours(bundle)?.elements.contains { $0.role == "checkbox" && $0.label == "I agree" && $0.value == "on" } ?? false }
                    Live.note("\(name): pressed the checkbox; reads 'on': \(on)")
                    #expect(on, "\(name): the checkbox did not turn on")
                }
                if let link = await ours(bundle)?.elements.first(where: { $0.role == "link" && $0.label == "Go to second page" }) {
                    try await Live.mac.press(link)
                    let moved = await Live.wait(upTo: 3) { await ours(bundle)?.windowTitle.contains("Second page") ?? false }
                    let after = await Live.mac.snapshot()
                    let address = after.elements.first { $0.canType && $0.value.contains("supersonic-web-check") }?.value.suffix(30) ?? "?"
                    Live.note("\(name): pressed the link on our page; title became 'Second page': \(moved) (title '\(after.windowTitle)', address ends '\(address)')")
                    #expect(moved, "\(name): the link on our page did nothing")
                }

                // Scrolling: positive is down, so what is on the page moves up. Then back to the top.
                if let before = await ours(bundle), let mark = before.elements.first(where: { $0.role == "button" && $0.label == "Greet" }) {
                    let middle = CGPoint(x: before.windowFrame.midX, y: before.windowFrame.midY)
                    t = Live.now()
                    try await Live.mac.scroll(dx: 0, dy: 6, at: middle)
                    let scrollTime = Live.now() - t
                    let movedUp = await Live.wait(upTo: 2) {
                        guard let now = await ours(bundle) else { return false }
                        guard let again = now.elements.first(where: { $0.role == "button" && $0.label == "Greet" }) else { return true }
                        return again.frame.minY < mark.frame.minY - 20
                    }
                    try await Live.mac.scroll(dx: 0, dy: -40, at: middle)
                    let back = await Live.wait(upTo: 2) {
                        await ours(bundle)?.elements.first(where: { $0.role == "button" && $0.label == "Greet" })?.frame.minY == mark.frame.minY
                    }
                    Live.note("\(name): scroll down 6 lines in \(Live.ms(scrollTime)); the page moved up: \(movedUp); scroll up again put it back: \(back)")
                    #expect(movedUp, "\(name): scrolling down did not move the page up")
                    #expect(back, "\(name): scrolling up did not bring the page back")
                }

                // 3. example.com: press its link through Accessibility, go back, click it with the real mouse.
                // When this browser is the one web addresses open in, go through the controller's own
                // `open(url:)`, and the way people say it, without "https://". The page lands in the
                // browser's most recent window, which is ours.
                let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com/")!)
                if let handler, Bundle(url: handler)?.bundleIdentifier == bundle {
                    t = Live.now()
                    try await Live.mac.open(url: URL(string: "example.com")!)
                    Live.note("\(name): open(url: example.com) through the controller took \(Live.ms(Live.now() - t)); in front afterwards: \(Live.frontBundle() == bundle)")
                } else {
                    try await open(URL(string: "https://example.com/")!)
                }
                pages.count += 1
                guard await Live.wait(upTo: 10, { await ours(bundle)?.windowTitle.contains("Example Domain") ?? false }) else {
                    Issue.record("\(name): example.com did not load"); return
                }
                await Live.pause(0.5)
                snap = await Live.timedSnapshot("\(name) (example.com)")
                Live.dump(snap, first: 14)
                let isExample: (ScreenSnapshot?) -> Bool = { $0?.windowTitle.contains("Example Domain") ?? false && !($0?.windowTitle.contains("Domains") ?? false) }
                guard let link = snap.elements.first(where: { $0.role == "link" && $0.canPress && $0.frame.minY > snap.windowFrame.minY + 60 }) else {
                    Issue.record("\(name): no link found on example.com"); return
                }
                t = Live.now()
                try await Live.mac.press(link)
                let pressTime = Live.now() - t
                let changed = await Live.wait(upTo: 10) { let s = await ours(bundle); return s != nil && !isExample(s) }
                let title = await ours(bundle)?.windowTitle ?? "?"
                Live.note("\(name): pressed \(Live.describe(link)) through Accessibility in \(Live.ms(pressTime)); page changed: \(changed) (title now '\(title)')")
                #expect(changed, "\(name): pressing the link did not change the page")

                if changed, await ours(bundle) != nil {
                    try await Live.mac.key("cmd+[")
                    let back = await Live.wait(upTo: 10) { isExample(await ours(bundle)) }
                    Live.note("\(name): cmd+[ went back to example.com: \(back)")
                    await Live.pause(0.5)
                    if back, let again = await ours(bundle)?.elements.first(where: { $0.role == "link" && $0.label == link.label }) {
                        t = Live.now()
                        try await Live.mac.click(at: CGPoint(x: again.frame.midX, y: again.frame.midY), count: 1, right: false)
                        let clickTime = Live.now() - t
                        let changedAgain = await Live.wait(upTo: 10) { let s = await ours(bundle); return s != nil && !isExample(s) }
                        Live.note("\(name): real mouse click on the link at \(Int(again.frame.midX)),\(Int(again.frame.midY)) in \(Live.ms(clickTime)); page changed: \(changedAgain)")
                        #expect(changedAgain, "\(name): a real click on the link did not change the page")
                    }
                }
            }
        }

        static func cleanUp(bundle: String, name: String, opened: Int) async {
            // Close exactly the tabs opened here: Command-W once per page, each time only while one of
            // our pages is the one in front. Then, for anything missed, the close button of windows
            // that show one of our pages and hold no other tab.
            await Live.pause(0.3)
            var closedTabs = 0
            for _ in 0..<opened {
                guard await Live.wait(upTo: 1.5, { await ours(bundle) != nil }) else { break }
                try? await Live.mac.key("cmd+w")
                closedTabs += 1
                await Live.pause(0.6)
            }
            if let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier {
                var result = await Live.closeWindows(of: pid, titled: ourTitles)
                await Live.pause(0.5)
                // A browser may ask something before it lets a window go; the only answer given is "Not Now".
                if await Live.declineSheets(of: pid) > 0 {
                    await Live.pause(0.5)
                    let again = await Live.closeWindows(of: pid, titled: ourTitles)
                    result = (result.closed + again.closed, again.skipped)
                }
                await Live.pause(0.5)
                let left = await Live.windowTitles(of: pid).filter { t in ourTitles.contains { t.contains($0) } }.count
                Live.note("\(name): opened \(opened) pages; closed \(closedTabs) tabs with Command-W and \(result.closed) windows by their close button; windows with our titles still open: \(left)")
                #expect(left == 0, "\(name): one of our windows is still open")
            }
            await Live.onQueue { Live.mac.reader.allowWebAccess = { ["com.apple.Safari", "com.google.Chrome"].contains($0) } }
        }
    }
}
