// The menu-bar item. A plain NSMenu on purpose: it is the one piece of
// macOS interface that always opens, never takes the keyboard from another
// app, and keeps working when everything else is busy, which is what Quit
// needs. The menu is rebuilt from MenuModel each time it opens.
import AppKit

@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let state: () -> MenuState
    private let perform: (MenuAction) -> Void
    /// Called as the menu opens. Onboarding uses it to come back until it is finished.
    var onOpen: (() -> Void)?
    private var variant: MenuBarGlyph.Variant?

    init(state: @escaping () -> MenuState, perform: @escaping (MenuAction) -> Void) {
        self.state = state
        self.perform = perform
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.toolTip = "SuperSonic"
        setGlyph(.off)
    }

    func setGlyph(_ variant: MenuBarGlyph.Variant) {
        guard variant != self.variant else { return }
        self.variant = variant
        item.button?.image = MenuBarGlyph.image(variant)
    }

    static func glyph(for display: HUDDisplay) -> MenuBarGlyph.Variant {
        if display.phase == .error { return .problem }
        if !display.running { return .off }
        return display.muted ? .muted : .on
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for entry in MenuModel.entries(state()) { menu.addItem(Self.item(for: entry, target: self)) }
    }

    func menuWillOpen(_ menu: NSMenu) { onOpen?() }

    /// The items as they would be shown, for the smoke run.
    func currentTitles() -> [String] {
        menuNeedsUpdate(menu)
        return menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    static func item(for entry: MenuEntry, target: StatusItemController) -> NSMenuItem {
        switch entry.kind {
        case .separator:
            return .separator()
        case .header:
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case let .action(action):
            let item = NSMenuItem(title: entry.title, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = action.rawValue
            item.isEnabled = entry.enabled
            item.state = entry.checked ? .on : .off
            if let hotkey = entry.hotkey {
                // Shown beside the title. The shortcut itself is registered system-wide by HotkeyCenter.
                item.keyEquivalent = hotkey.menuKeyEquivalent
                item.keyEquivalentModifierMask = modifierFlags(hotkey.modifiers)
            } else if action == .settings {
                item.keyEquivalent = ","
            } else if action == .quit {
                item.keyEquivalent = "q"
            }
            return item
        }
    }

    static func modifierFlags(_ modifiers: Hotkey.Modifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = MenuAction(rawValue: raw) else { return }
        perform(action)
    }
}
