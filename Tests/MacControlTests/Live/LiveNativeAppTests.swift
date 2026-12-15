import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

extension LiveChecks {
    @Suite struct LiveNativeApps {
        @Test func finderWindowOnATempFolder() async throws {
            let before = FrontApps.current()
            let folder = try Live.scratch().appendingPathComponent("supersonic finder check")
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["alpha.txt", "bravo.txt", "charlie notes.md"] {
                try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            }
            try await Live.open([folder], in: "/System/Library/CoreServices/Finder.app")
            let ours: (ScreenSnapshot) -> Bool = { $0.bundleID == "com.apple.finder" && $0.windowTitle == "supersonic finder check" }
            let front = await Live.wait { ours(await Live.mac.snapshot()) }
            #expect(front, "our Finder window did not come to the front")
            if front, let pid = FrontApps.current()?.pid {
                await Live.pause(0.5)
                var snap = await Live.timedSnapshot("Finder (temp folder, as it opened)")
                // Counts only: the columns beside ours list the user's own folders.
                Live.note("  kinds: \(Live.census(snap))")
                let views = ["icon view", "list view", "column view", "gallery view"]
                // The view new Finder windows open in is the user's setting; SUPERSONIC_LIVE_FINDER_VIEW
                // names it when an earlier run was cut short before putting it back.
                let original = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_FINDER_VIEW"]
                    ?? snap.elements.first { views.contains($0.label) && $0.value == "on" }?.label
                // Each view builds its list differently; a file must be findable and pickable by name in all.
                // A different file in each view, so a selection left over from the view before proves nothing.
                for (view, file) in [("list view", "bravo"), ("icon view", "alpha"), ("column view", "charlie")] {
                    guard ours(snap), let button = snap.elements.first(where: { $0.role == "radio button" && $0.label == view }) else {
                        Issue.record("no '\(view)' button"); continue
                    }
                    do { try await Live.mac.press(button) } catch { Issue.record("\(error)"); continue }
                    await Live.pause(0.6)
                    snap = await Live.timedSnapshot("Finder (\(view))", times: 3)
                    guard ours(snap) else { Issue.record("lost our Finder window"); break }
                    let names = snap.elements.filter { e in ["alpha", "bravo", "charlie"].contains { e.label.contains($0) } }
                    for e in names { Live.note("  " + Live.describe(e)) }
                    if ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_RAW"] != nil {
                        let mine = ["alpha", "bravo", "charlie"]
                        for line in await Live.rawTree(maxNodes: 900, only: { info in mine.contains { info.value.contains($0) || info.description.contains($0) || info.title.contains($0) } }) {
                            Live.note("RAW " + line)
                        }
                    }
                    guard let item = names.first(where: { $0.label.contains(file) && $0.canPress }) else {
                        // Column view opens on the first columns; ours is off to the right until scrolled to.
                        Live.note("Finder (\(view)): '\(file)' is not on screen as something to press")
                        if view != "column view" { Issue.record("no pressable '\(file)' in \(view)") }
                        continue
                    }
                    #expect(item.value != "selected")
                    let t = Live.now()
                    do { try await Live.mac.press(item) } catch { Issue.record("\(error)"); continue }
                    let took = Live.now() - t
                    let selected = await Live.wait(upTo: 2) {
                        let now = await Live.mac.snapshot()
                        return ours(now) && now.elements.contains { $0.label.contains(file) && $0.value == "selected" }
                    }
                    Live.note("Finder (\(view)): pressed \(Live.describe(item)) in \(Live.ms(took)); shows as selected: \(selected)")
                    #expect(selected)
                }
                // Leave the window in the view it opened in, then close it.
                snap = await Live.mac.snapshot()
                if let original, ours(snap), let button = snap.elements.first(where: { $0.role == "radio button" && $0.label == original }), button.value != "on" {
                    try? await Live.mac.press(button)
                    await Live.pause(0.3)
                }
                let closed = await Live.closeWindow(of: pid, titled: "supersonic finder check")
                Live.note("Finder: view put back to '\(original ?? "?")', closed our window \(closed)")
            }
            try? FileManager.default.removeItem(at: folder)
            await Live.restoreFront(before)
        }

        @Test func systemSettingsLookOnly() async throws {
            let before = FrontApps.current()
            let bundle = "com.apple.systempreferences"
            let wasRunning = Live.isRunning(bundle)
            let t = Live.now()
            let name = try await Live.mac.open(app: "system settings")
            Live.note("open 'system settings' -> '\(name)' in \(Live.ms(Live.now() - t)) (was running: \(wasRunning))")
            #expect(await Live.wait { Live.frontBundle() == bundle })
            await Live.pause(1.0)
            let snap = await Live.timedSnapshot("System Settings")
            // Looked at, never pressed. Only counts are reported: the window shows the user's own details.
            let pressable = snap.elements.filter { $0.canPress && !$0.label.isEmpty }.count
            let fields = snap.elements.filter(\.canType).count
            Live.note("System Settings: kinds: \(Live.census(snap)); \(pressable) named things to press, \(fields) to type into")
            #expect(pressable > 10)
            if !wasRunning { await Live.quit(bundle) }
            await Live.restoreFront(before)
        }

        @Test func openAppsBySpokenName() async throws {
            let before = FrontApps.current()
            // Finding the app, without opening anything.
            let index = AppIndex()
            var t = Live.now()
            let all = index.all()
            Live.note("app index: \(all.count) apps found in \(Live.ms(Live.now() - t))")
            for spoken in ["chrome", "vs code", "system settings", "text edit", "the calculator app", "word", "power point", "zoom", "finder", "crome", "Sned", "spotify"] {
                t = Live.now()
                let match = AppMatcher.find(spoken, in: all)
                let took = Live.now() - t
                switch match {
                case .found(let app): Live.note("  '\(spoken)' -> \(app.name) (\(Live.ms(took)))")
                case .none(let closest): Live.note("  '\(spoken)' -> nothing; closest \(closest ?? "none") (\(Live.ms(took)))")
                }
            }
            // Opening: one that is not running, and ones that are. Opening a browser asks it for
            // its pages; these are the user's own browsers, so for this check nothing is asked.
            await Live.onQueue { Live.mac.reader.allowWebAccess = { _ in false } }
            var started: [String] = []
            for (spoken, bundle) in [("calculator", "com.apple.calculator"), ("text edit", "com.apple.TextEdit"), ("chrome", "com.google.Chrome"), ("vs code", "com.microsoft.VSCode")] {
                // Calculator and TextEdit come with macOS; the other two are opened only where they are installed.
                guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else {
                    Live.note("open '\(spoken)': not installed on this Mac, skipped")
                    continue
                }
                let wasRunning = Live.isRunning(bundle)
                if !wasRunning { started.append(bundle) }
                t = Live.now()
                let name = try await Live.mac.open(app: spoken)
                let took = Live.now() - t
                let front = Live.frontBundle()
                Live.note("open '\(spoken)' -> '\(name)' in \(Live.ms(took)), \(wasRunning ? "was running" : "cold start"); in front afterwards: \(front == bundle)")
                #expect(front == bundle)
                await Live.pause(0.3)
            }
            do {
                _ = try await Live.mac.open(app: "Sned")
                Issue.record("'Sned' should match nothing")
            } catch {
                Live.note("open 'Sned' -> error: \(error)")
            }
            for bundle in started { await Live.quit(bundle) }
            await Live.onQueue { Live.mac.reader.allowWebAccess = { ["com.apple.Safari", "com.google.Chrome"].contains($0) } }
            await Live.restoreFront(before)
        }
    }
}
