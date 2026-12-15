// Starting and ending the app.
//
// The Edit menu is adapted from Freefall (MIT License, Copyright (c) 2026
// Freefall contributors): app/Sources/FixtureApp/main.swift. See
// THIRD-PARTY-NOTICES.md.
import AppKit

/// Quit must work within a second, whatever the agent or the audio is
/// doing. The polite path (close the session, then exit) is given most of
/// that second; this ends the process when it is up. It runs on a
/// background thread on purpose, so it works even if the main thread is the
/// thing that is stuck.
enum QuitGuard {
    static let limit: TimeInterval = 0.6
    private static let lock = NSLock()
    private static var armed = false

    static func arm() {
        let first = lock.withLock { () -> Bool in
            defer { armed = true }
            return !armed
        }
        guard first else { return }
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + limit) { _exit(0) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let environment: AppEnvironment
    private let smoke: SmokeOptions?
    private(set) var controller: AppController?
    private var smokeRun: SmokeRun?
    private var realRun: RealRun?

    init(environment: AppEnvironment, smoke: SmokeOptions?) {
        self.environment = environment
        self.smoke = smoke
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = AppController(environment: environment)
        self.controller = controller
        controller.launch()
        if let smoke, smoke.real {
            realRun = RealRun(controller: controller, environment: environment, options: smoke)
            realRun?.begin()
        } else if let smoke {
            smokeRun = SmokeRun(controller: controller, escape: environment.escape, options: smoke)
            smokeRun?.begin()
        }
    }

    /// Quit from anywhere macOS can ask for it (the menu, logging out, `osascript`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        controller?.quit()
        // quit() exits the process itself, within QuitGuard's limit.
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller?.reopened()
        return false
    }
}

/// A menu-bar app shows no menu bar of its own, but its windows still need one behind the scenes: it is what
/// makes Command-C, Command-V and Command-A work in a text field, Command-W close a window and Command-Q quit.
@MainActor
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Quit SuperSonic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for (title, menu) in [("SuperSonic", app), ("Edit", edit), ("Window", window)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}

@MainActor
enum AppMain {
    private static var delegate: AppDelegate?
    private static var signals: [DispatchSourceSignal] = []

    static func run(environment: AppEnvironment, smoke: SmokeOptions?) -> Never {
        let app = NSApplication.shared
        // A menu-bar app: no Dock icon, no main menu. (The bundled app also says so in Info.plist with LSUIElement.)
        app.setActivationPolicy(.accessory)
        if smoke == nil { waitForOlderCopyToLeave() }
        let delegate = AppDelegate(environment: environment, smoke: smoke)
        self.delegate = delegate
        app.delegate = delegate
        app.mainMenu = MainMenu.make()
        quitOnSignals()
        app.run()
        exit(0)
    }

    /// `kill` and Ctrl-C quit the same way the menu does. Handled off the main thread, so they work even if it is stuck.
    private static func quitOnSignals() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInteractive))
            source.setEventHandler {
                QuitGuard.arm()
                DispatchQueue.main.async { MainActor.assumeIsolated { delegate?.controller?.quit() } }
            }
            source.resume()
            signals.append(source)
        }
    }

    /// One SuperSonic at a time: two would mean two menu-bar icons and two displays. A copy that is on its way out
    /// (a relaunch) is given a moment to leave; if another is here to stay, this one bows out.
    private static func waitForOlderCopyToLeave() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }  // not bundled: a development run
        let me = ProcessInfo.processInfo.processIdentifier
        func others() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
                $0.processIdentifier != me && !$0.isTerminated
            }
        }
        let deadline = Date().addingTimeInterval(2)
        while !others().isEmpty && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if !others().isEmpty { exit(0) }
    }
}
