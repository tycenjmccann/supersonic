// "Esc twice stops everything." MacControl's InputWatcher is the real
// source of that signal; the app only needs "call me when it happens",
// which is this protocol. The composition root adapts InputWatcher to it.
//
// KeyMonitorEscapeWatcher does the same job with AppKit's key monitors, for
// the smoke run, where no event tap should be made. It only looks at
// whether a key is Esc, keeps nothing, and works once Accessibility is
// granted (macOS delivers no keys to a global monitor before that, without
// any error).
import AppKit
import Carbon.HIToolbox

@MainActor
protocol EscapeWatching: AnyObject {
    /// Called on the main actor when Esc is pressed twice in a row.
    var onDoubleEscape: (() -> Void)? { get set }
    /// True while macOS hides every key press from watchers (a password field has the keyboard).
    /// Esc twice cannot be seen then, and the display says so.
    var cannotSeeKeys: Bool { get }
    func start()
    func stop()
}

@MainActor
final class KeyMonitorEscapeWatcher: EscapeWatching {
    var onDoubleEscape: (() -> Void)?
    private var monitors: [Any] = []
    private var detector = DoubleTapDetector()
    private static let escapeKeyCode: UInt16 = 53

    var cannotSeeKeys: Bool { IsSecureEventInputEnabled() }

    func start() {
        guard monitors.isEmpty else { return }
        // Keys going to other apps.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.keyDown(event) }
        }) {
            monitors.append(global)
        }
        // Keys going to our own windows (Settings, the typing panel).
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.keyDown(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    func stop() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        detector.reset()
    }

    private func keyDown(_ event: NSEvent) {
        guard event.keyCode == Self.escapeKeyCode, !event.isARepeat else {
            // Esc, a letter, Esc is not "Esc twice".
            if event.keyCode != Self.escapeKeyCode { detector.reset() }
            return
        }
        if detector.tap(at: event.timestamp) { onDoubleEscape?() }
    }
}
