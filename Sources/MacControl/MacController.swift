// Reading and operating the Mac: the one type the rest of SuperSonic uses.
// Every call hops to one private queue, so calls from any task run one at a
// time, in order, and never block a thread the app needs.
import AppKit
import ApplicationServices
import SuperSonicTypes

public final class MacController: MacControlling, @unchecked Sendable {
    /// How long a read may wait for another app, and how long a press may.
    /// A press gets longer: the app is doing real work before it answers.
    static let readTimeout: Float = 0.25
    static let actTimeout: Float = 1.0

    let queue = DispatchQueue(label: "supersonic.mac-control", qos: .userInteractive)
    /// Only touched on `queue`.
    let reader = SnapshotReader()
    let sink: EventSink
    let apps = AppIndex()
    let ownPID = ProcessInfo.processInfo.processIdentifier
    private let trusted: () -> Bool
    let displays: () -> [DisplayInfo]
    private let layout: (Character) -> KeyboardLayout.Stroke?
    private var activationWatch: NSObjectProtocol?

    public convenience init() {
        self.init(sink: SystemEventSink(), preparesApps: true)
    }

    /// For tests: input goes to `sink`, and the Mac's answers can be made up.
    /// - Parameter preparesApps: ask browsers for their web content as they come to the front.
    init(
        sink: EventSink,
        preparesApps: Bool = false,
        trusted: @escaping () -> Bool = { AXIsProcessTrusted() },
        displays: @escaping () -> [DisplayInfo] = ScreenCapture.displays,
        layout: @escaping (Character) -> KeyboardLayout.Stroke? = { KeyboardLayout.shared.stroke(for: $0) }
    ) {
        self.sink = sink
        self.trusted = trusted
        self.displays = displays
        self.layout = layout
        if preparesApps { startPreparingApps() }
    }

    deinit {
        if let activationWatch { NSWorkspace.shared.notificationCenter.removeObserver(activationWatch) }
    }

    /// Which apps may be asked to expose their web content, by bundle id. Every browser and
    /// Electron app by default. Asking changes the app a little (Chrome and Electron apps
    /// behave as they do with VoiceOver on), so an app can be left out here.
    public func setWebContentPolicy(_ allow: @escaping @Sendable (_ bundleID: String) -> Bool) {
        queue.async { self.reader.allowWebAccess = allow }
    }

    /// Chrome takes two seconds to show its pages after it is first asked. So it is asked
    /// early: for the app in front now, and for each app as it comes to the front. (The
    /// second needs a main run loop, which the app has and a command-line run may not;
    /// without it the first snapshot of a browser waits for the page instead.)
    private func startPreparingApps() {
        // Finding the installed apps takes a moment the first time: do it before anyone asks.
        DispatchQueue.global(qos: .utility).async { [apps] in _ = apps.all() }
        queue.async { [weak self] in
            guard let self, let front = FrontApps.current(excluding: self.ownPID) else { return }
            self.reader.prepare(pid: front.pid)
        }
        activationWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            self?.queue.async { self?.reader.prepare(pid: pid) }
        }
    }

    public var permissions: MacPermissions {
        MacPermissions(accessibility: trusted(), screenRecording: CGPreflightScreenCaptureAccess())
    }

    // MARK: - Seeing

    public func snapshot() async -> ScreenSnapshot {
        await withCheckedContinuation { done in
            queue.async {
                AXElement.setTimeout(Self.readTimeout)
                done.resume(returning: self.reader.take())
            }
        }
    }

    public func screenshot(windowOnly: Bool) async throws -> Screenshot {
        guard CGPreflightScreenCaptureAccess() else { throw MacControlError.screenRecordingOff }
        let window: CGRect? = await withCheckedContinuation { done in
            queue.async { done.resume(returning: self.frontWindowFrame()) }
        }
        if windowOnly, window == nil { throw MacControlError.noWindow }
        return try await ScreenCapture.take(window: window, windowOnly: windowOnly, excluding: ownPID)
    }

    /// The frame of the window in front, from Accessibility, else from the window list.
    private func frontWindowFrame() -> CGRect? {
        if trusted(), let front = FrontApps.current(excluding: ownPID) {
            AXElement.setTimeout(Self.readTimeout)
            let app = AXElement.application(front.pid)
            let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute)
            if let frame = window?.frame, frame.width > 1, frame.height > 1 { return frame }
        }
        return WindowList.onScreen().first { $0.layer == 0 && $0.pid != ownPID && $0.frame.width > 40 && $0.frame.height > 40 }?.frame
    }

    // MARK: - Mouse and keyboard

    public func click(at point: CGPoint, count: Int, right: Bool) async throws {
        try await run { cancel in
            try self.requireOnScreen(point)
            try self.post(InputPlans.click(at: point, count: count, right: right), cancel: cancel)
        }
    }

    public func type(_ text: String) async throws {
        if text.isEmpty { return }
        try await run { cancel in
            try self.post(InputPlans.typing(text), cancel: cancel)
        }
    }

    public func key(_ combo: String) async throws {
        let parsed = try KeyCombo.parse(combo)
        try await run { cancel in
            try self.post(parsed.events(layout: self.layout), cancel: cancel)
        }
    }

    public func scroll(dx: Int, dy: Int, at point: CGPoint?) async throws {
        try await run { cancel in
            if let point { try self.requireOnScreen(point) }
            try self.post(InputPlans.scroll(dx: dx, dy: dy, at: point), cancel: cancel)
        }
    }

    // MARK: - Plumbing

    /// Runs `work` on the queue. Cancelling the calling task stops a long run of input
    /// (a page of typing) at the next gap between keys.
    func run<T>(_ work: @escaping (CancelFlag) throws -> T) async throws -> T {
        guard trusted() else { throw MacControlError.accessibilityOff }
        let cancel = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
                queue.async {
                    do { done.resume(returning: try work(cancel)) } catch { done.resume(throwing: error) }
                }
            }
        } onCancel: {
            cancel.set()
        }
    }

    func requireOnScreen(_ point: CGPoint) throws {
        guard displays().contains(where: { $0.frame.contains(point) }) else { throw MacControlError.offScreen }
    }

    /// Posts events in order. If it stops part-way (cancelled, or the Mac refuses an
    /// event), every key and button still down is let go: a stuck Command key would
    /// turn the user's next keystroke into a shortcut.
    func post(_ events: [InputEvent], cancel: CancelFlag) throws {
        var keys: [UInt16] = []
        var text: String?
        var button: (point: CGPoint, button: MouseButton, click: Int)?
        do {
            for event in events {
                // Only between strokes, never with something held down. A drag is the one
                // exception: it can last seconds, so it stops at its next point and the
                // button is let go there.
                var dragging = false
                if case .mouseDrag = event { dragging = true }
                if keys.isEmpty, text == nil, button == nil || dragging, cancel.isSet { throw CancellationError() }
                try sink.post(event)
                switch event {
                case .key(let code, let down, _):
                    if down { keys.append(code) } else { keys.removeAll { $0 == code } }
                case .text(let chunk, let down):
                    text = down ? chunk : nil
                case .mouseDown(let p, let b, let click):
                    button = (p, b, click)
                case .mouseDrag(let p, _):
                    // Where the pointer is now: if the run stops, the button comes up here.
                    button?.point = p
                case .mouseUp:
                    button = nil
                case .mouseMove, .scroll, .pause:
                    break
                }
            }
        } catch {
            if let text { try? sink.post(.text(text, down: false)) }
            for code in keys.reversed() { try? sink.post(.key(code: code, down: false, flags: 0)) }
            if let button { try? sink.post(.mouseUp(button.point, button.button, click: button.click)) }
            throw error
        }
    }
}

/// Set from the caller's task when it is cancelled, read on the queue.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
