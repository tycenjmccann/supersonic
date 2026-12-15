// Typing a request instead of saying it. The display itself never takes
// the keyboard, so typing gets its own small panel, opened only when the
// user asks for it (the menu, or the keyboard button on the display). It
// takes keys without bringing SuperSonic to the front, and closes on
// Return, Esc or a click elsewhere.
//
// The set-up of the floating panel is adapted from Freefall (MIT License,
// Copyright (c) 2026 Freefall contributors):
// app/Sources/FreefallClient/UI/Overlay.swift. See THIRD-PARTY-NOTICES.md.
import AppKit
import SwiftUI

struct TypeView: View {
    @State var text = ""
    @FocusState private var focused: Bool
    var onSend: (String) -> Void = { _ in }
    var onCancel: () -> Void = {}

    static let size = CGSize(width: 480, height: 56)
    static let pad: CGFloat = 20

    var body: some View {
        HStack(spacing: 12) {
            MachMark(lineWidth: 1.6, colors: [Theme.Palette.you, Theme.Palette.sonic], tipColor: Theme.Palette.ink)
                .frame(width: 28, height: 28)
            TextField("Type what you would say", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.Typeface.text(16))
                .foregroundStyle(Theme.Palette.ink)
                .focused($focused)
                .onSubmit { onSend(text) }
            Text("↩")
                .font(Theme.Typeface.meta(12))
                .foregroundStyle(Theme.Palette.ink2)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.Palette.well))
                .padding(.trailing, 14)
        }
        .padding(.leading, 16)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(PillShape().fill(Theme.Palette.surface))
        .overlay(PillShape().strokeBorder(Theme.brand, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
        .padding(Self.pad)
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
    }
}

final class TypePanel: NSPanel {
    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    var onCancel: () -> Void = {}

    // Unlike the display, this panel is for typing.
    override var canBecomeKey: Bool { true }

    /// Esc, whichever part of the panel has the keyboard.
    override func cancelOperation(_ sender: Any?) { onCancel() }
}

@MainActor
final class TypePanelController: NSObject, NSWindowDelegate {
    private var panel: TypePanel?
    var onSend: ((String) -> Void)?

    func present() {
        close()
        let size = CGSize(width: TypeView.size.width + TypeView.pad * 2, height: TypeView.size.height + TypeView.pad * 2)
        let panel = TypePanel(size: size)
        let view = TypeView(
            onSend: { [weak self] text in
                self?.close()
                self?.onSend?(text)
            },
            onCancel: { [weak self] in self?.close() })
        panel.contentView = NSHostingView(rootView: view)
        panel.onCancel = { [weak self] in self?.close() }
        panel.delegate = self
        if let visible = Screens.underPointer()?.visibleFrame {
            // Upper third of the screen the pointer is on: near where the eyes already are.
            panel.setFrameOrigin(CGPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - visible.height * 0.3).rounded()))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.orderOut(nil)
    }

    /// A click somewhere else means the user has moved on.
    func windowDidResignKey(_ notification: Notification) { close() }
}
