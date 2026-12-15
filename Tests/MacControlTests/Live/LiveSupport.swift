// Checks that drive the real Mac. They run only when SUPERSONIC_LIVE_MAC is
// set, because they open apps, move the pointer and type:
//
//   SUPERSONIC_LIVE_MAC=1 swift test --build-path .build-mac --filter MacControlTests.LiveChecks
//
// They work only in apps and windows they open themselves and close exactly
// those afterwards.
import AppKit
import ApplicationServices
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

/// Every live check hangs off this one suite, so that they run one at a time: they share
/// one screen, one pointer and one keyboard.
@Suite("Live", .serialized, .enabled(if: Live.enabled))
enum LiveChecks {}

enum Live {
    static let enabled = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_MAC"] != nil

    /// One controller for every live check. It may ask only the two browsers under
    /// test for their web content, so a window that steals the focus mid-check is
    /// read but never switched into its screen-reader mode.
    static let mac: MacController = {
        let controller = MacController(sink: SystemEventSink())
        controller.reader.allowWebAccess = { ["com.apple.Safari", "com.google.Chrome"].contains($0) }
        return controller
    }()

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func ms(_ seconds: TimeInterval) -> String { String(format: "%.0f ms", seconds * 1000) }

    /// Results go to the test log and to a file, so a run leaves a record behind.
    static func note(_ line: String) {
        print("LIVE | " + line)
        guard let dir = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_LOG"] else { return }
        let url = URL(fileURLWithPath: dir)
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Quits an app this run started. Never call it for an app that was already open.
    static func quit(_ bundleID: String) async {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) { app.terminate() }
        for _ in 0..<40 where isRunning(bundleID) { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    static func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Waits until `check` passes, looking every 50 ms. Other apps may be busy on the same
    /// screen, so nothing is assumed to happen at once.
    static func wait(upTo seconds: TimeInterval = 3, _ check: () async -> Bool) async -> Bool {
        let deadline = now() + seconds
        while now() < deadline {
            if await check() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await check()
    }

    static func frontBundle() -> String { FrontApps.current()?.bundleID ?? "" }

    /// A folder inside the build folder for files these checks make. Nothing is written elsewhere.
    static func scratch() throws -> URL {
        let base = ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_TMP"]
            ?? FileManager.default.currentDirectoryPath + "/.build-mac/live-tmp"
        let url = URL(fileURLWithPath: base)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Puts an app back in front, so the screen is left as it was found.
    static func restoreFront(_ before: FrontApp?) async {
        guard let before, !before.bundlePath.isEmpty, FrontApps.current()?.pid != before.pid else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: before.bundlePath), configuration: config)
    }

    /// Opens files or a folder in an app and brings it forward.
    static func open(_ urls: [URL], in appPath: String) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: appPath), configuration: config)
    }

    /// Runs something on the controller's queue, where its Accessibility state lives.
    static func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in mac.queue.async { done.resume(returning: work()) } }
    }

    /// The whole content of a listed element, read straight from Accessibility (a snapshot cuts long text).
    static func fullValue(of element: ScreenElement) async -> String? {
        await onQueue { mac.reader.handle(for: element)?.node.string(kAXValueAttribute) }
    }

    /// Closes the one window of `pid` whose title contains `title`, by pressing its close button.
    @discardableResult
    static func closeWindow(of pid: pid_t, titled title: String) async -> Bool {
        await onQueue {
            let app = AXElement.application(pid)
            for window in app.elements(kAXWindowsAttribute) ?? [] where (window.string(kAXTitleAttribute) ?? "").contains(title) {
                if let close = window.element(kAXCloseButtonAttribute) { return close.perform(kAXPressAction) == .success }
            }
            return false
        }
    }

    /// Closes every window of `pid` whose title contains one of `titles`, by its close button,
    /// unless the window holds more than one tab (then other tabs in it are not ours to close).
    /// Returns how many it closed and how many it left alone.
    static func closeWindows(of pid: pid_t, titled titles: [String]) async -> (closed: Int, skipped: Int) {
        await onQueue {
            var closed = 0, skipped = 0
            let tree = LiveAXTree()
            for window in AXElement.application(pid).elements(kAXWindowsAttribute) ?? [] {
                let title = window.string(kAXTitleAttribute) ?? ""
                guard titles.contains(where: { title.contains($0) }) else { continue }
                // Count the tabs: radio buttons marked as tab buttons anywhere near the top of the window.
                var tabs = 0
                var stack: [(AXElement, Int)] = [(window, 0)]
                var seen = 0
                while let (node, depth) = stack.popLast(), seen < 300 {
                    seen += 1
                    guard let (info, children) = tree.read(node) else { continue }
                    if info.role == "AXWebArea" { continue }
                    if info.role == "AXRadioButton", info.subrole == "AXTabButton" { tabs += 1 }
                    if depth < 8 { for c in children { stack.append((c, depth + 1)) } }
                }
                if tabs <= 1, let button = window.element(kAXCloseButtonAttribute), button.perform(kAXPressAction) == .success {
                    closed += 1
                } else {
                    skipped += 1
                }
            }
            return (closed, skipped)
        }
    }

    /// Answers "Not Now" on any sheet of `pid` that offers it (Safari asking to save a password).
    /// Never presses anything else on a sheet. Returns how many it answered.
    static func declineSheets(of pid: pid_t) async -> Int {
        await onQueue {
            var n = 0
            for window in AXElement.application(pid).elements(kAXWindowsAttribute) ?? [] {
                for sheet in (window.elements(kAXChildrenAttribute) ?? []) where sheet.role == "AXSheet" {
                    for button in (sheet.elements(kAXChildrenAttribute) ?? []) where button.role == "AXButton" && button.string(kAXTitleAttribute) == "Not Now" {
                        if button.perform(kAXPressAction) == .success { n += 1 }
                    }
                }
            }
            return n
        }
    }

    static func windowTitles(of pid: pid_t) async -> [String] {
        await onQueue { (AXElement.application(pid).elements(kAXWindowsAttribute) ?? []).map { $0.string(kAXTitleAttribute) ?? "" } }
    }

    /// A snapshot with its timing, taken `times` times; reports the fastest and the slowest.
    static func timedSnapshot(_ what: String, times: Int = 5) async -> ScreenSnapshot {
        var all: [TimeInterval] = []
        var snap = await mac.snapshot()
        var stats = await readerStats()
        note("\(what): first snapshot \(ms(stats.seconds)), \(snap.elements.count) elements, \(stats.nodesRead) nodes read, ended \(stats.end)\(stats.firstContact ? ", first contact" : "")")
        for _ in 0..<times {
            let t = now()
            snap = await mac.snapshot()
            all.append(now() - t)
            stats = await readerStats()
        }
        all.sort()
        note("\(what): snapshot median \(ms(all[all.count / 2])) (fastest \(ms(all[0])), slowest \(ms(all[all.count - 1]))), \(snap.elements.count) elements, \(stats.nodesRead) nodes read, ended \(stats.end); app '\(snap.app)' window '\(snap.windowTitle)' frame \(snap.windowFrame)")
        return snap
    }

    static func readerStats() async -> SnapshotStats {
        await withCheckedContinuation { done in mac.queue.async { done.resume(returning: mac.reader.stats) } }
    }

    /// How many of each kind a snapshot lists: "button 12, text 30, ...".
    static func census(_ snap: ScreenSnapshot) -> String {
        var counts: [String: Int] = [:]
        for e in snap.elements { counts[e.role, default: 0] += 1 }
        return counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }

    static func describe(_ e: ScreenElement) -> String {
        var s = "\(e.id) \(e.role) '\(e.label)'"
        if !e.value.isEmpty { s += " = '\(e.value.prefix(60))'" }
        if !e.enabled { s += " (disabled)" }
        if e.focused { s += " (focused)" }
        s += " @\(Int(e.frame.minX)),\(Int(e.frame.minY)) \(Int(e.frame.width))x\(Int(e.frame.height))"
        return s
    }

    static func dump(_ snap: ScreenSnapshot, first: Int = 40) {
        note("  kinds: \(census(snap))")
        for e in snap.elements.prefix(first) { note("  " + describe(e)) }
        if snap.elements.count > first { note("  … and \(snap.elements.count - first) more") }
    }

    /// The raw Accessibility tree under the front window, for working out how an app is built.
    /// Values are cut short and nothing is pressed.
    static func rawTree(maxNodes: Int = 400, maxDepth: Int = 30, only: ((AXNodeInfo) -> Bool)? = nil) async -> [String] {
        await onQueue {
            guard let front = FrontApps.current() else { return [] }
            let app = AXElement.application(front.pid)
            guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) else { return ["no window"] }
            let tree = LiveAXTree()
            var out: [String] = []
            var stack: [(AXElement, Int)] = [(window, 0)]
            var seen = 0
            while let (node, depth) = stack.popLast(), seen < maxNodes {
                guard let (info, children) = tree.read(node) else { continue }
                seen += 1
                if only?(info) ?? true {
                    var line = String(repeating: "  ", count: depth) + info.role
                    if !info.subrole.isEmpty { line += "/" + info.subrole }
                    if !info.title.isEmpty { line += " title='\(info.title.prefix(40))'" }
                    if !info.description.isEmpty { line += " desc='\(info.description.prefix(40))'" }
                    if !info.value.isEmpty { line += " value='\(info.value.prefix(40))'" }
                    if !info.placeholder.isEmpty { line += " placeholder='\(info.placeholder.prefix(40))'" }
                    if let f = info.frame { line += " @\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))" }
                    if info.selected { line += " selected" }
                    if info.focused { line += " focused" }
                    line += " kids=\(children.count) actions=\(node.actions.joined(separator: ","))"
                    out.append(line)
                }
                if depth < maxDepth { for c in children.reversed() { stack.append((c, depth + 1)) } }
            }
            return out
        }
    }
}
