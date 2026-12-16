// The window the user is looking at: the focused window of the app in front.
// The recorder asks where it is and the file finder asks what file it shows.
import ApplicationServices
import Foundation

enum FrontWindow {
    /// How long the other app may take to answer. Set on the two things asked, not for
    /// the whole process, so a press the controller is waiting on keeps its own time.
    static let wait: Float = 0.25

    /// The focused window of the app in front, never SuperSonic's own. Nil when
    /// Accessibility is off or the app has no window.
    static func focused(excluding own: pid_t = ProcessInfo.processInfo.processIdentifier) -> AXElement? {
        guard AXIsProcessTrusted(), let front = FrontApps.current(excluding: own) else { return nil }
        let app = AXElement.application(front.pid)
        AXUIElementSetMessagingTimeout(app.ref, wait)
        guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(window.ref, wait)
        return window
    }

    /// Where it is, in screen points: from Accessibility, else from the window list.
    static func frame(excluding own: pid_t = ProcessInfo.processInfo.processIdentifier) -> CGRect? {
        if let frame = focused(excluding: own)?.frame, frame.width > 1, frame.height > 1 { return frame }
        return WindowList.onScreen().first { $0.layer == 0 && $0.pid != own && $0.frame.width > 40 && $0.frame.height > 40 }?.frame
    }
}

/// Work that waits on something else (another app's answer, a Spotlight search) runs
/// here, off the caller's thread.
enum Background {
    static func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
        }
    }
}
