import AppKit
import ApplicationServices
import Foundation
import Testing
@testable import MacControl

/// For clearing up after a live check that was cut short. Each one does nothing unless
/// its own environment variable is set, and touches only windows showing one of the
/// pages the browser checks open.
extension LiveChecks {
    @Suite struct LiveCleanup {
        /// SUPERSONIC_CLOSE_TABS_IN=chrome: Command-W, only while one of our pages is in front.
        /// With SUPERSONIC_SWITCH_OFF set, the browser's web-content switch is turned off again too.
        @Test func closeOurTabs() async throws {
            guard let name = ProcessInfo.processInfo.environment["SUPERSONIC_CLOSE_TABS_IN"] else { return }
            let before = FrontApps.current()
            _ = try await Live.mac.open(app: name)
            await Live.pause(0.5)
            var closed = 0
            for _ in 0..<4 {
                let snap = await Live.mac.snapshot()
                guard LiveBrowsers.ourTitles.contains(where: { snap.windowTitle.contains($0) }) else { break }
                try await Live.mac.key("cmd+w")
                closed += 1
                await Live.pause(0.7)
            }
            Live.note("closed \(closed) of our tabs in \(name)")
            if ProcessInfo.processInfo.environment["SUPERSONIC_SWITCH_OFF"] != nil, let pid = FrontApps.current()?.pid {
                let off = await Live.onQueue { () -> Bool in
                    let app = AXElement.application(pid)
                    app.set(WebAccess.enhanced, kCFBooleanFalse)
                    return app.bool(WebAccess.enhanced) == false
                }
                Live.note("web content switch off again: \(off)")
            }
            await Live.restoreFront(before)
        }

        /// SUPERSONIC_SWITCH_STATE=com.google.Chrome: says whether a browser's web-content switch is
        /// on, and with SUPERSONIC_SWITCH_OFF set turns it off. Nothing is brought to the front.
        @Test func webContentSwitch() async throws {
            guard let bundle = ProcessInfo.processInfo.environment["SUPERSONIC_SWITCH_STATE"] else { return }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                let pid = app.processIdentifier
                let off = ProcessInfo.processInfo.environment["SUPERSONIC_SWITCH_OFF"] != nil
                let (before, after) = await Live.onQueue { () -> (Bool?, Bool?) in
                    let element = AXElement.application(pid)
                    let before = element.bool(WebAccess.enhanced)
                    if off, before == true { element.set(WebAccess.enhanced, kCFBooleanFalse) }
                    return (before, element.bool(WebAccess.enhanced))
                }
                let ours = await Live.windowTitles(of: pid).filter { t in LiveBrowsers.ourTitles.contains { t.contains($0) } }.count
                Live.note("\(bundle): web content switch was \(String(describing: before)), is now \(String(describing: after)); windows showing our pages: \(ours)")
            }
        }

        /// SUPERSONIC_CLEANUP_BUNDLE=com.apple.Safari: for an app a check launched and could not quit.
        /// Answers "Not Now" on its sheets, closes its windows that show our pages, then quits it.
        @Test func closeOurWindowsAndQuit() async throws {
            guard let bundle = ProcessInfo.processInfo.environment["SUPERSONIC_CLEANUP_BUNDLE"] else { return }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundle) {
                let pid = app.processIdentifier
                let declined = await Live.declineSheets(of: pid)
                await Live.pause(1)
                let closed: Int = await Live.onQueue {
                    var n = 0
                    for window in AXElement.application(pid).elements(kAXWindowsAttribute) ?? [] {
                        let title = window.string(kAXTitleAttribute) ?? ""
                        guard LiveBrowsers.ourTitles.contains(where: { title.contains($0) }) else { continue }
                        if window.element(kAXCloseButtonAttribute)?.perform(kAXPressAction) == .success { n += 1 }
                    }
                    return n
                }
                await Live.pause(1)
                let asked = app.terminate()
                await Live.pause(2)
                Live.note("answered 'Not Now' on \(declined) sheets, closed \(closed) windows, asked it to quit: \(asked); still running: \(Live.isRunning(bundle))")
            }
        }
    }
}
