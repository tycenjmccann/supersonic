// SuperSonic's look, in one place.
//
// Palette: two voices and a warning on a night-sky ground.
//   - Sonic blue is the user: listening, hearing.
//   - Boom magenta is SuperSonic: speaking, acting.
//   - The two blended mean a hand-over: connecting, thinking, the brand.
//   - Amber is for notices and problems.
// Type: SF Expanded Heavy, upper case, leaning forward, for the few words
// that name a state; plain SF for sentences; SF Mono for small labels.
//
// The light and dark colour helper and the colour from a hex number are
// adapted from Freefall (MIT License, Copyright (c) 2026 Freefall
// contributors): app/Sources/FreefallClient/UI/Theme.swift. See
// THIRD-PARTY-NOTICES.md.
import AppKit
import SwiftUI

enum Theme {
    /// A colour with a light and a dark value, resolved by the window's appearance when drawn.
    static func dynamic(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(hex: dark, alpha: darkAlpha) : NSColor(hex: light, alpha: lightAlpha)
        })
    }

    enum Palette {
        static let you = dynamic(0x0B79E3, 0x45B7FF)
        static let sonic = dynamic(0xDD1F7A, 0xFF4FA0)
        static let alert = dynamic(0xB85C00, 0xFFB224)

        static let ink = dynamic(0x0C1122, 0xF3F6FF)
        static let ink2 = dynamic(0x4A5474, 0xA6B0D2)
        static let ink3 = dynamic(0x8791B2, 0x66709A)

        /// The display and cards.
        static let surface = dynamic(0xFFFFFF, 0x0D1326)
        /// Wells and insets inside a surface.
        static let well = dynamic(0xEEF1F8, 0x070B18)
        /// Window backgrounds.
        static let ground = dynamic(0xF5F6FB, 0x090D1B)
        static let hairline = dynamic(0x0C1122, 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.13)

        /// The night sky: the brand panel and the app icon, the same in light and dark.
        static let night = Color(nsColor: NSColor(hex: 0x0B1022))
        static let nightHigh = Color(nsColor: NSColor(hex: 0x1A2550))
        static let onNight = Color(nsColor: NSColor(hex: 0xF3F6FF))
        static let onNight2 = Color(nsColor: NSColor(hex: 0x9BA6CC))
        /// The two voices at full strength, for use on the night sky.
        static let youBright = Color(nsColor: NSColor(hex: 0x45B7FF))
        static let sonicBright = Color(nsColor: NSColor(hex: 0xFF4FA0))
    }

    /// Blue into magenta, left to right: the user's voice becoming SuperSonic's.
    static let brand = LinearGradient(colors: [Palette.you, Palette.sonic], startPoint: .leading, endPoint: .trailing)
    static let brandBright = LinearGradient(
        colors: [Palette.youBright, Palette.sonicBright], startPoint: .leading, endPoint: .trailing)

    enum Typeface {
        /// State names and titles.
        static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.expanded) }
        static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
        /// Small labels and shortcuts.
        static func meta(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .monospaced) }
    }

    enum Motion {
        static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    }
}

extension Tone {
    /// The colours a tone draws with, from the tail (left) to the nose (right).
    var colors: [Color] {
        switch self {
        case .you: return [Theme.Palette.you.opacity(0.55), Theme.Palette.you]
        case .sonic: return [Theme.Palette.sonic.opacity(0.55), Theme.Palette.sonic]
        case .both: return [Theme.Palette.you, Theme.Palette.sonic]
        case .quiet: return [Theme.Palette.ink3.opacity(0.7), Theme.Palette.ink3]
        case .alert: return [Theme.Palette.alert.opacity(0.7), Theme.Palette.alert]
        }
    }

    /// The single colour for text and small marks in this tone.
    var accent: Color {
        switch self {
        case .you: return Theme.Palette.you
        case .sonic, .both: return Theme.Palette.sonic
        case .quiet: return Theme.Palette.ink3
        case .alert: return Theme.Palette.alert
        }
    }

    var gradient: LinearGradient { LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing) }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension View {
    /// The forward lean of the display type. SF Expanded has no italic, so the lean is drawn.
    func leaning(_ amount: CGFloat = 0.16) -> some View {
        modifier(Lean(amount: amount))
    }
}

private struct Lean: ViewModifier {
    let amount: CGFloat
    func body(content: Content) -> some View {
        content.visualEffect { view, proxy in
            // Shear around the middle of the text so it stays where the layout put it.
            view.transformEffect(CGAffineTransform(a: 1, b: 0, c: -amount, d: 1, tx: amount * proxy.size.height / 2, ty: 0))
        }
    }
}

/// A word or two in the display type: upper case, wide, leaning forward.
struct DisplayText: View {
    let text: String
    var size: CGFloat = 13
    var tracking: CGFloat = 0.6

    init(_ text: String, size: CGFloat = 13, tracking: CGFloat = 0.6) {
        self.text = text
        self.size = size
        self.tracking = tracking
    }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.Typeface.display(size))
            .tracking(tracking)
            .lineLimit(1)
            .fixedSize()
            .leaning()
    }
}

/// A shortcut drawn as keycaps: ⌃ ⌥ S.
struct Keycaps: View {
    let hotkey: Hotkey
    var onNight = false

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(hotkey.keycaps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(Theme.Typeface.meta(11))
                    .foregroundStyle(onNight ? Theme.Palette.onNight : Theme.Palette.ink)
                    .frame(minWidth: 20, minHeight: 20)
                    .padding(.horizontal, cap.count > 1 ? 5 : 0)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(onNight ? Color.white.opacity(0.10) : Theme.Palette.well))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(onNight ? Color.white.opacity(0.18) : Theme.Palette.hairline, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hotkey.display)
    }
}
