// Which app the user is working in right now.
//
// The reading of the window list is adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/Capture.swift. See THIRD-PARTY-NOTICES.md.
import AppKit
import ApplicationServices

struct FrontApp: Equatable {
    let pid: pid_t
    let name: String
    let bundleID: String
    let bundlePath: String
}

enum FrontApps {
    /// The app in front, never SuperSonic itself: when SuperSonic's own window is in
    /// front, the user still means the app behind it.
    ///
    /// Three sources, because each fails somewhere. `NSWorkspace` goes stale in a process
    /// without a main run loop (a command-line run). The Accessibility system's own answer
    /// fails for seconds at a time. A freshly made `NSRunningApplication` always knows
    /// whether its app is active, so that is what settles it.
    static func current(excluding own: pid_t = ProcessInfo.processInfo.processIdentifier) -> FrontApp? {
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != own, isActive(pid) {
            return describe(pid)
        }
        // Whoever owns a window on screen and says it is active.
        let windows = WindowList.onScreen()
        var asked = Set<pid_t>([own])
        for w in windows where asked.insert(w.pid).inserted && isActive(w.pid) {
            return describe(w.pid)
        }
        // An active app with no window at all (Finder showing only the desktop).
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if asked.insert(app.processIdentifier).inserted, isActive(app.processIdentifier) { return describe(app.processIdentifier) }
        }
        // SuperSonic itself is in front: the app behind it.
        return windows.first { $0.layer == 0 && $0.pid != own && $0.frame.width > 40 && $0.frame.height > 40 }.flatMap { describe($0.pid) }
    }

    /// Asked through a new object each time: an existing one keeps the answer it had.
    static func isActive(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.isActive ?? false
    }

    static func describe(_ pid: pid_t) -> FrontApp? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return FrontApp(pid: pid, name: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "",
                        bundlePath: app.bundleURL?.path ?? "")
    }
}

/// One window as the window server lists it.
struct ListedWindow: Equatable {
    let pid: pid_t
    /// 0 for ordinary windows; menus, the Dock and overlays sit on higher layers.
    let layer: Int
    /// Screen points, origin at the top left of the main display.
    let frame: CGRect
    var alpha: Double = 1
}

enum WindowList {
    /// The layer open menus are drawn on (`NSPopUpMenuWindowLevel`).
    static let menuLayer = 101

    /// Every window on screen, front to back.
    static func onScreen() -> [ListedWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return info.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return ListedWindow(pid: pid, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0, frame: frame,
                                alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// Whether a real click at `point` meant for `pid` would land on another app's
    /// ordinary window instead. Overlays on other layers are ignored: most of them let
    /// clicks through and there is no way to ask. Pure, so tests give it a list.
    static func isCovered(_ point: CGPoint, for pid: pid_t, in windows: [ListedWindow], own: pid_t) -> Bool {
        for w in windows where w.alpha > 0 && w.pid != own && w.frame.contains(point) {
            if w.pid == pid { return false }
            if w.layer == 0 { return true }
        }
        return false
    }
}
