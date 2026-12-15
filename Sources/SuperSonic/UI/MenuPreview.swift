// A drawing of the menu-bar menu, for the picture mode only. macOS draws
// the real menu and it cannot be drawn off screen; this draws the same
// entries from the same MenuModel, so the words, order, ticks and
// shortcuts in the picture are the ones the real menu gets.
import SwiftUI

struct MenuPreview: View {
    let entries: [MenuEntry]
    let glyph: MenuBarGlyph.Variant

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Image(nsImage: MenuBarGlyph.image(glyph))
                .renderingMode(.template)
                .foregroundStyle(Theme.Palette.ink)
                .frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.Palette.ink.opacity(0.12)))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in row(entry) }
            }
            .padding(5)
            // As wide as its longest entry, like a real menu.
            .frame(minWidth: 290)
            .fixedSize()
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        }
    }

    @ViewBuilder private func row(_ entry: MenuEntry) -> some View {
        switch entry.kind {
        case .separator:
            Rectangle().fill(Theme.Palette.hairline).frame(height: 1).padding(.vertical, 5).padding(.horizontal, 9)
        case .header:
            Text(entry.title)
                .font(Theme.Typeface.text(12))
                .foregroundStyle(Theme.Palette.ink3)
                .padding(.leading, 24)
                .frame(height: 22)
        case let .action(action):
            HStack(spacing: 0) {
                Text(entry.checked ? "✓" : "").font(Theme.Typeface.text(12, .semibold)).frame(width: 15, alignment: .leading)
                Text(entry.title).font(Theme.Typeface.text(13))
                Spacer(minLength: 12)
                Text(shortcut(entry, action)).font(Theme.Typeface.text(13)).foregroundStyle(Theme.Palette.ink3)
            }
            .foregroundStyle(entry.enabled ? Theme.Palette.ink : Theme.Palette.ink3)
            .padding(.horizontal, 9)
            .frame(height: 22)
        }
    }

    private func shortcut(_ entry: MenuEntry, _ action: MenuAction) -> String {
        if let hotkey = entry.hotkey { return hotkey.display }
        switch action {
        case .settings: return "⌘,"
        case .quit: return "⌘Q"
        default: return ""
        }
    }
}
