// The onboarding window. The rules that keep it from being lost:
//   - it opens in the middle of the screen the pointer is on;
//   - it floats above other apps' windows, so System Settings opening on
//     top cannot bury it;
//   - while it is open it re-reads the permissions on a timer, and comes
//     back to the front the moment one is answered.
import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let model: OnboardingModel
    private var window: NSWindow?
    private var poll: Timer?

    init(model: OnboardingModel) {
        self.model = model
        super.init()
        model.onAnswered = { [weak self] in self?.comeBack() }
        model.onClose = { [weak self] in self?.close() }
    }

    var isOpen: Bool { window?.isVisible ?? false }

    /// Open, or bring back, the window. `activate` false shows it without taking the keyboard (used while the menu is open).
    func present(activate: Bool = true) {
        if window == nil { window = makeWindow() }
        guard let window else { return }
        if !window.isVisible {
            model.begin()
            Windows.center(window, on: Screens.underPointer())
        }
        window.orderFrontRegardless()
        if activate { comeBack() }
        startPolling()
    }

    func close() {
        window?.close()
    }

    /// Bring the app and the window to the front: a permission was answered, or the user asked for the window.
    private func comeBack() {
        guard let window, window.isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: OnboardingView.size), styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "SuperSonic Setup"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // Above other apps, so the Settings window macOS opens does not cover it.
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = NSHostingView(rootView: OnboardingView(model: model))
        window.setContentSize(OnboardingView.size)
        window.delegate = self
        return window
    }

    private func startPolling() {
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    func windowWillClose(_ notification: Notification) {
        poll?.invalidate()
        poll = nil
    }
}

@MainActor
enum Windows {
    /// Put a window in the middle of a screen's usable area, a little above centre like macOS does.
    static func center(_ window: NSWindow, on screen: NSScreen?) {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let origin = CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + visible.height * 0.06)
        window.setFrameOrigin(CGPoint(x: origin.x.rounded(), y: min(origin.y, visible.maxY - size.height).rounded()))
    }
}
