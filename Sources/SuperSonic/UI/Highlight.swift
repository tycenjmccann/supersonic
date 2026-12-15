// The highlight on the thing SuperSonic is acting on: an outline with a
// sonic boom, so a room full of people can see where it clicked.
//
// One small click-through window is moved to the target, rather than one
// clear window over each display: nothing is composited over the user's
// screens except while a target is set.
//
// The set-up of the floating panel is adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/UI/Overlay.swift. See THIRD-PARTY-NOTICES.md.
import AppKit
import SwiftUI

@MainActor
final class HighlightModel: ObservableObject {
    /// The outline inside the window, from the window's top left.
    @Published var outline = CGRect.zero
    /// When this target first appeared, so the rings start from the beginning for each new target.
    @Published var appeared = Date.distantPast
    @Published var clock: HUDClock = .live(paused: true)
}

struct HighlightView: View {
    @ObservedObject var model: HighlightModel

    var body: some View {
        Ticking(clock: model.clock) { time in
            HighlightRings(
                outline: model.outline,
                age: model.clock == .live(paused: false) ? max(0, Date().timeIntervalSince(model.appeared)) : time)
        }
    }
}

/// The drawing itself: `age` is seconds since the target appeared.
struct HighlightRings: View {
    let outline: CGRect
    let age: Double

    var body: some View {
        let radius = min(9, min(outline.width, outline.height) / 2)
        ZStack(alignment: .topLeading) {
            Color.clear
            // Two shock rings leave the outline, one after the other, then it holds steady.
            ForEach(0..<2, id: \.self) { index in
                let progress = (age - Double(index) * 0.22) / 0.7
                if progress > 0 && progress < 1 {
                    let grow = CGFloat(6 + 30 * progress)
                    RoundedRectangle(cornerRadius: radius + grow, style: .continuous)
                        .strokeBorder(Theme.Palette.sonicBright.opacity(0.8 * (1 - progress)), lineWidth: 2.5 - 1.5 * progress)
                        .frame(width: outline.width + grow * 2, height: outline.height + grow * 2)
                        .offset(x: outline.minX - grow, y: outline.minY - grow)
                }
            }
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.brandBright, lineWidth: 2.5)
                .frame(width: outline.width, height: outline.height)
                .shadow(color: Theme.Palette.sonicBright.opacity(0.75), radius: 7)
                // Pops in a touch large and settles.
                .scaleEffect(1 + 0.08 * max(0, 1 - age / 0.18))
                .offset(x: outline.minX, y: outline.minY)
        }
        .accessibilityHidden(true)
    }
}

final class HighlightPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the user's windows, just under the display itself.
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Never in the way: every click goes to what is underneath.
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class HighlightController {
    private let panel = HighlightPanel()
    private let model = HighlightModel()
    private var current: CGRect?
    private var fade: Timer?
    private var linger = HighlightLinger()
    /// For a smoke run that must not be seen: the window is placed but never put on screen.
    var staysOffScreen = false
    private var lingerTimer: Timer?

    init() {
        panel.contentView = NSHostingView(rootView: HighlightView(model: model))
    }

    /// The frame of the highlight window, or nil when nothing is highlighted. For the smoke run.
    var frame: CGRect? { panel.isVisible ? panel.frame : nil }
    var windowNumber: Int { panel.windowNumber }
    var letsClicksThrough: Bool { panel.ignoresMouseEvents }
    /// Where the outline really is on screen (AppKit coordinates), or nil when nothing is highlighted.
    var outlineOnScreen: CGRect? { panel.isVisible ? HUDMouseRule.onScreen(model.outline, window: panel.frame) : nil }

    /// A picture of the highlight as its window is drawing it now, taken from the window itself. For the smoke run.
    func snapshot() -> Data? {
        guard panel.isVisible, let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The agent's latest target (contract coordinates), and whether a session is on. The highlight follows a
    /// target at once, stays a little after the agent clears it, and goes at once when the session stops.
    func follow(target: CGRect?, running: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        linger.update(target: target, running: running, now: now)
        show(linger.visible(at: now))
        lingerTimer?.invalidate()
        lingerTimer = nil
        if let expires = linger.expires {
            lingerTimer = Timer.scheduledTimer(withTimeInterval: max(0.01, expires - now), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.show(self.linger.visible(at: ProcessInfo.processInfo.systemUptime + 0.001))
                }
            }
        }
    }

    /// `target` is in contract coordinates: points from the top left of the primary display.
    func show(_ target: CGRect?) {
        guard target != current else { return }
        current = target
        guard let target, let placement = HighlightPlacement(target: target, layout: Screens.layout) else {
            hide()
            return
        }
        fade?.invalidate()
        fade = nil
        model.outline = placement.outline
        model.appeared = Date()
        model.clock = .live(paused: false)
        panel.setFrame(placement.window, display: true)
        panel.alphaValue = 1
        if !staysOffScreen { panel.orderFrontRegardless() }
    }

    private func hide() {
        guard panel.isVisible, fade == nil else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }
        fade = Timer.scheduledTimer(withTimeInterval: 0.22, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fade = nil
                // A new target may have arrived while fading.
                if self.current == nil {
                    self.panel.orderOut(nil)
                    self.model.clock = .live(paused: true)
                }
            }
        }
    }
}
