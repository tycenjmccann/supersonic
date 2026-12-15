// The window the display lives in. It floats above everything on every
// Space, can be dragged by its body, and can never take the keyboard: the
// user keeps typing in their own app while it is on screen. It also lets
// clicks through to what is underneath unless a person has brought the
// pointer to rest on it (see HUDMouseRule).
//
// The set-up of the floating panel is adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/UI/Overlay.swift. See THIRD-PARTY-NOTICES.md.
import AppKit
import SwiftUI

final class HUDPanel: NSPanel {
    /// The parts of the window that are buttons, in window coordinates. A press there is a click; anywhere else it starts a drag.
    /// (The window only takes presses at all while the pointer rests on the drawn card.)
    var isControl: (NSPoint) -> Bool = { _ in false }
    /// Called when the user starts dragging the window.
    var onDragStart: () -> Void = {}

    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // The card draws its own shadow; the window's would outline the clear rectangle around it.
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isFloatingPanel = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // Click-through until HUDController finds the pointer resting on the card.
        ignoresMouseEvents = true
    }

    // The two lines that keep the keyboard where the user left it.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isControl(event.locationInWindow) {
            // The window server moves the window; no key window is needed for that.
            onDragStart()
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }
}

/// A hosting view whose buttons answer the first click, although their window is never the key window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class HUDController {
    let model: HUDModel
    private let panel: HUDPanel
    private let settings: AppSettings
    private var levelTimer: Timer?
    private var hideTimer: Timer?
    private var moveTimer: Timer?
    private var moveObserver: NSObjectProtocol?
    /// True from the moment the user starts dragging until the new place has been stored. Only then does a move
    /// of the window count as "the user put it here"; moves we make ourselves never do.
    private var dragging = false
    private var frameBeforeDrag = CGRect.zero
    /// For a smoke run that must not be seen: everything runs, but the window is never put on screen.
    var staysOffScreen = false
    /// Called thirty times a second while the display is up, for what changes with time alone (the caption keeping pace with the voice).
    var onTick: (() -> Void)?
    /// When the pointer came to rest on the card (system uptime), or nil while it is elsewhere.
    private var restingSince: TimeInterval?

    init(model: HUDModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        panel = HUDPanel(size: HUDMetrics.window)
        let host = FirstClickHostingView(rootView: HUDView(model: model))
        host.frame = CGRect(origin: .zero, size: HUDMetrics.window)
        panel.contentView = host
        model.captionsBelow = settings.placement.captionsBelow
        panel.isControl = { [weak self] point in self?.controlsRect().contains(point) ?? false }
        panel.onDragStart = { [weak self] in
            guard let self else { return }
            self.dragging = true
            self.frameBeforeDrag = self.panel.frame
            // Look again shortly even if the window never moves: a press without a drag must end too.
            self.windowMoved()
        }
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowMoved() }
        }
    }

    var isVisible: Bool { panel.isVisible }
    var windowNumber: Int { panel.windowNumber }
    var frame: CGRect { panel.frame }
    var canTakeKeyboard: Bool { panel.canBecomeKey || panel.canBecomeMain }
    var letsClicksThrough: Bool { panel.ignoresMouseEvents }
    /// True once the view has told the panel where its buttons are, so a press on one is a click and not a drag.
    var buttonsMeasured: Bool { controlsRect().width > 0 }

    /// A picture of the display as its window is drawing it now, taken from the window itself. For the smoke run.
    func snapshot() -> Data? {
        guard let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Show the new state. The display comes up when a session starts and leaves shortly after it ends.
    func update(_ display: HUDDisplay) {
        model.display = display
        switch display.phase {
        case .off:
            // Stay a moment so "off" is seen, then go.
            if panel.isVisible { leave(after: 1.4) }
        case .error:
            // A problem must be seen even if the display was not up yet; then it gets out of the way by itself.
            show()
            leave(after: 20)
        default:
            show()
        }
    }

    private func leave(after seconds: TimeInterval) {
        guard hideTimer == nil else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    func show() {
        hideTimer?.invalidate()
        hideTimer = nil
        if !panel.isVisible, !staysOffScreen {
            // Each time it appears, it appears on the screen the pointer is on.
            place(on: Screens.underPointer())
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                panel.animator().alphaValue = 1
            }
        }
        model.clock = .live(paused: false)
        if levelTimer == nil {
            let timer = Timer(timeInterval: 1 / LevelHistory.rate, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.model.levels.tick()
                    self?.updateMouse()
                    self?.onTick?()
                }
            }
            // Common mode, so the waveform keeps moving while a menu is open or the display is being dragged.
            RunLoop.main.add(timer, forMode: .common)
            levelTimer = timer
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        levelTimer?.invalidate()
        levelTimer = nil
        model.clock = .live(paused: true)
        panel.ignoresMouseEvents = true
        restingSince = nil
        panel.orderOut(nil)
    }

    /// Decide, thirty times a second, whether the display takes clicks or lets them through.
    private func updateMouse() {
        let pointer = NSEvent.mouseLocation
        let window = panel.frame
        let over = model.cardFrames.contains { HUDMouseRule.onScreen($0, window: window).contains(pointer) }
        let now = ProcessInfo.processInfo.systemUptime
        if over {
            if restingSince == nil { restingSince = now }
        } else {
            restingSince = nil
        }
        let takes = HUDMouseRule.takesClicks(
            pointerOverCard: over, restedFor: restingSince.map { now - $0 } ?? 0, acting: model.display.phase == .acting,
            dragging: dragging)
        if panel.ignoresMouseEvents == takes { panel.ignoresMouseEvents = !takes }
    }

    /// Settings changed where the display sits.
    func placementChanged() {
        guard panel.isVisible else { return }
        place(on: panel.screen ?? Screens.underPointer())
    }

    private func place(on screen: NSScreen?) {
        guard let screen else { return }
        let placement = settings.placement
        model.captionsBelow = placement.captionsBelow
        let pill = placement.pillFrame(visible: screen.visibleFrame)
        panel.setFrame(HUDPlacement.windowFrame(pill: pill, captionsBelow: placement.captionsBelow), display: true)
    }

    private func windowMoved() {
        guard dragging else { return }
        // The notification can come many times during one drag; act once it has been still for a moment.
        moveTimer?.invalidate()
        moveTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragEnded() }
        }
    }

    private func dragEnded() {
        guard NSEvent.pressedMouseButtons == 0 else {
            windowMoved()  // still held: look again shortly
            return
        }
        dragging = false
        // Pressed and let go without moving: nothing to remember.
        guard panel.frame != frameBeforeDrag else { return }
        let pill = HUDPlacement.pillFrame(window: panel.frame, captionsBelow: model.captionsBelow)
        let screen = Screens.showing(pill) ?? panel.screen ?? Screens.underPointer()
        guard let screen else { return }
        // Remembered as a place relative to the screen, then snapped so the whole pill is on it.
        settings.placement = HUDPlacement.custom(pill: pill, visible: screen.visibleFrame)
        place(on: screen)
    }

    /// The strip that holds the pill's buttons, in window coordinates (origin bottom left).
    private func controlsRect() -> CGRect {
        // SwiftUI measures from the top of the window; AppKit from the bottom.
        let reported = model.controlsFrame
        guard reported.width > 0 else { return .zero }
        return CGRect(x: reported.minX, y: HUDMetrics.window.height - reported.maxY, width: reported.width, height: reported.height)
            .insetBy(dx: -4, dy: -4)
    }
}

/// The Mac's displays, as AppKit sees them now.
@MainActor
enum Screens {
    static var layout: ScreenLayout { ScreenLayout(frames: NSScreen.screens.map(\.frame)) }

    /// The screen the pointer is on, which is where a person is looking.
    static func underPointer() -> NSScreen? {
        let screens = NSScreen.screens
        guard let index = ScreenLayout(frames: screens.map(\.frame)).display(containing: NSEvent.mouseLocation) else {
            return NSScreen.main
        }
        return screens[index]
    }

    static func showing(_ rect: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        return ScreenLayout(frames: screens.map(\.frame)).display(showing: rect).map { screens[$0] }
    }
}
