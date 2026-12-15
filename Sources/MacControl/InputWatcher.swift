// Watches the keyboard and mouse without touching them, to notice two things:
// Esc pressed twice (stop everything) and the user taking over (pause).
// It only listens: events pass through unchanged. It learns whether a key was
// Esc and nothing else about it, and keeps no record of any key.
//
// The event tap is adapted from Freefall (MIT License, Copyright (c) 2026
// Freefall contributors): app/Sources/FreefallClient/InputTap.swift. See
// THIRD-PARTY-NOTICES.md.
import Carbon
import CoreGraphics
import Foundation

public final class InputWatcher: @unchecked Sendable {
    /// What the user touched.
    public enum Activity: Sendable, Hashable {
        case keyboard
        /// A click, or the pointer moved on purpose (not a bumped desk).
        case mouse
        case scroll
    }

    /// The mark on every event SuperSonic posts ("SSONIC" in ASCII). Events that
    /// carry it are SuperSonic's own and are never reported as the user's.
    public static let eventTag: Int64 = 0x5353_4F4E_4943

    private let core: InputWatcherCore

    /// - Parameter escapeWindow: how close together two Esc presses must be, in seconds.
    public init(escapeWindow: TimeInterval = 1.0) {
        core = InputWatcherCore(escapeWindow: escapeWindow)
    }

    deinit { core.stop() }

    /// Called when Esc is pressed twice within the window. Runs on the watcher's own
    /// thread: hop to the main actor before touching the interface.
    public var onEscapeTwice: (@Sendable () -> Void)? {
        get { core.lock.withLock { core.escapeTwice } }
        set { core.lock.withLock { core.escapeTwice = newValue } }
    }

    /// Called when the user (not SuperSonic) presses a key, clicks, scrolls or moves the
    /// pointer, at most five times a second per kind. Runs on the watcher's own thread.
    public var onUserActivity: (@Sendable (Activity) -> Void)? {
        get { core.lock.withLock { core.userActivity } }
        set { core.lock.withLock { core.userActivity = newValue } }
    }

    public var isRunning: Bool { core.lock.withLock { core.tap != nil } }

    /// True while macOS hides key presses from every watcher (a password field has the
    /// focus). Esc twice cannot be seen then; the mouse still is.
    public static var keyboardIsHidden: Bool { IsSecureEventInputEnabled() }

    /// Starts watching. False when macOS refuses, which means Accessibility permission is off.
    /// Safe to call again once it is granted, and safe to call when already running.
    @discardableResult
    public func start() -> Bool { core.start() }

    public func stop() { core.stop() }

    /// One event, as the tap would deliver it (tests call this with events they build).
    func handle(_ type: CGEventType, _ event: CGEvent) { core.handle(type, event) }
}

/// The part the event tap holds on to. Separate from `InputWatcher` so the tap can keep
/// it alive for as long as events may still arrive, whatever happens to the watcher.
final class InputWatcherCore: @unchecked Sendable {
    let lock = NSLock()
    var arbiter = InputArbiter()
    var escapeTwice: (@Sendable () -> Void)?
    var userActivity: (@Sendable (InputWatcher.Activity) -> Void)?
    var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(escapeWindow: TimeInterval) {
        arbiter.escapeWindow = escapeWindow
    }

    func start() -> Bool {
        if lock.withLock({ tap != nil }) { return true }
        // Retained here, released when the watching thread ends.
        let me = Unmanaged.passRetained(self)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                           eventsOfInterest: Self.mask, callback: inputWatcherCallback, userInfo: me.toOpaque())
        else {
            me.release()
            return false
        }
        // Its own thread and run loop: it works the same in the app and in a command-line
        // run, and a busy main thread never delays Esc.
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            lock.withLock { runLoop = loop }
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .commonModes)
            me.release()
        }
        thread.name = "supersonic.input-watcher"
        thread.qualityOfService = .userInteractive
        lock.withLock { tap = port }
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { tap = nil; runLoop = nil }
            return (tap, runLoop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    private static let mask: CGEventMask = {
        let types: [CGEventType] = [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
        ]
        return types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    }()

    /// Reduces an event to the little the arbiter needs. The key code is compared with
    /// Esc here and goes no further.
    static func observe(_ type: CGEventType, _ event: CGEvent, time: TimeInterval) -> ObservedInput? {
        let own = event.getIntegerValueField(.eventSourceUserData) == InputWatcher.eventTag
        switch type {
        case .keyDown:
            return ObservedInput(
                kind: .keyDown, time: time, own: own,
                isEscape: event.getIntegerValueField(.keyboardEventKeycode) == Int64(KeyCodes.escape),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            )
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return ObservedInput(kind: .mouseDown, time: time, own: own)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let dx = event.getDoubleValueField(.mouseEventDeltaX)
            let dy = event.getDoubleValueField(.mouseEventDeltaY)
            return ObservedInput(kind: .mouseMove, time: time, own: own, distance: CGFloat(abs(dx) + abs(dy)))
        case .scrollWheel:
            return ObservedInput(kind: .scroll, time: time, own: own)
        default:
            return nil
        }
    }

    func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS switches a tap off when it is slow or the user holds certain keys; switch it back on.
            if let port = lock.withLock({ tap }) { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard let input = Self.observe(type, event, time: ProcessInfo.processInfo.systemUptime) else { return }
        let (signals, escape, activity) = lock.withLock { (arbiter.observe(input), escapeTwice, userActivity) }
        for signal in signals {
            switch signal {
            case .escapeTwice: escape?()
            case .activity(let kind): activity?(kind)
            }
        }
    }
}

/// A C callback cannot capture anything, so the core travels in `refcon`.
private func inputWatcherCallback(
    _: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<InputWatcherCore>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
