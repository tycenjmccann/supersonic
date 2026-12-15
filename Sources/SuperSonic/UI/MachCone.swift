// The mark: a shock cone. Something flying to the right faster than its own
// sound leaves each wave behind as a growing circle; the circles pile up
// along a cone. Here the circle's radius is half its distance from the tip,
// which is the picture for exactly Mach 2.
//
// One piece of geometry draws the app icon, the menu-bar glyph and the
// moving mark in the display's nose.
import AppKit
import SwiftUI

enum MachCone {
    /// In a unit square: where the tip is.
    static let tip = CGPoint(x: 0.84, y: 0.5)
    /// How far behind the tip the oldest wave's centre sits.
    static let reach: CGFloat = 0.54
    /// The three waves of the still mark, as fractions of `reach`.
    static let stillRings: [CGFloat] = [0.40, 0.70, 1.0]

    /// A wave that is `age` (0...1) old: centre and radius in the unit square.
    static func ring(_ age: CGFloat) -> (center: CGPoint, radius: CGFloat) {
        let distance = age * reach
        return (CGPoint(x: tip.x - distance, y: tip.y), distance / 2)
    }

    static func point(_ unit: CGPoint, in rect: CGRect) -> CGPoint {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        return CGPoint(x: origin.x + unit.x * side, y: origin.y + unit.y * side)
    }

    static func ringPath(_ age: CGFloat, in rect: CGRect) -> Path {
        let (center, radius) = ring(age)
        let side = min(rect.width, rect.height)
        let c = point(center, in: rect)
        let r = radius * side
        return Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    }

    /// The two edges of the cone, touching every wave. 30 degrees off the axis: sin(30°) = 1/2 = 1/Mach.
    static func conePath(in rect: CGRect, length: CGFloat = 0.78) -> Path {
        let apex = point(tip, in: rect)
        let dx = length * cos(CGFloat.pi / 6)
        let dy = length * sin(CGFloat.pi / 6)
        var path = Path()
        path.move(to: point(CGPoint(x: tip.x - dx, y: tip.y - dy), in: rect))
        path.addLine(to: apex)
        path.addLine(to: point(CGPoint(x: tip.x - dx, y: tip.y + dy), in: rect))
        return path
    }

    static func tipPath(in rect: CGRect, radius: CGFloat = 0.055) -> Path {
        let side = min(rect.width, rect.height)
        let c = point(tip, in: rect)
        let r = radius * side
        return Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    }
}

/// The still mark, for the brand panel and anywhere a logo is wanted.
struct MachMark: View {
    var lineWidth: CGFloat = 2
    /// Blue at the oldest wave, magenta at the tip.
    var colors: [Color] = [Theme.Palette.youBright, Theme.Palette.sonicBright]
    var tipColor: Color = .white

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: colors), startPoint: CGPoint(x: 0, y: size.height / 2),
                endPoint: CGPoint(x: size.width, y: size.height / 2))
            for age in MachCone.stillRings {
                context.stroke(MachCone.ringPath(age, in: rect), with: shading, lineWidth: lineWidth)
            }
            context.stroke(
                MachCone.conePath(in: rect), with: shading,
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            context.fill(MachCone.tipPath(in: rect), with: .color(tipColor))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The app icon: the mark on the night sky. Drawn at any size by the bundling script.
struct AppIconView: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            // Apple's icon grid: the tile takes about 80% of the canvas, the rest is room for its shadow.
            let tile = side * 0.805
            ZStack {
                RoundedRectangle(cornerRadius: tile * 0.2237, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [Theme.Palette.nightHigh, Theme.Palette.night], center: UnitPoint(x: 0.72, y: 0.5),
                            startRadius: 0, endRadius: tile * 0.75)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: tile * 0.2237, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: max(1, tile * 0.006))
                    )
                    .shadow(color: .black.opacity(0.35), radius: side * 0.02, y: side * 0.012)
                MachMark(lineWidth: tile * 0.038)
                    .frame(width: tile * 0.80, height: tile * 0.80)
                    .shadow(color: Theme.Palette.sonicBright.opacity(0.55), radius: tile * 0.05)
            }
            .frame(width: tile, height: tile)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// The glyph in the menu bar. A template image, so macOS tints it for light, dark and highlighted menu bars.
enum MenuBarGlyph {
    enum Variant: Equatable {
        case off
        case on
        case muted
        case problem
    }

    static func image(_ variant: Variant) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: true) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let rect = CGRect(x: 1, y: 0, width: 18, height: 18)
            // Off is drawn fainter: a template image keeps its alpha.
            let strength: CGFloat = variant == .off ? 0.55 : 1
            context.setStrokeColor(NSColor.black.withAlphaComponent(strength).cgColor)
            context.setFillColor(NSColor.black.withAlphaComponent(strength).cgColor)
            context.setLineWidth(1.25)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // Two waves read better than three at this size.
            for age in [0.52, 1.0] as [CGFloat] {
                context.addPath(MachCone.ringPath(age, in: rect).cgPath)
                context.strokePath()
            }
            context.addPath(MachCone.conePath(in: rect, length: 0.74).cgPath)
            context.strokePath()
            context.addPath(MachCone.tipPath(in: rect, radius: 0.085).cgPath)
            context.fillPath()
            switch variant {
            case .muted:
                // A slash across the mark, with a gap cut around it so it reads at 18 points.
                context.setBlendMode(.clear)
                context.setLineWidth(3.4)
                context.move(to: CGPoint(x: 3.5, y: 15))
                context.addLine(to: CGPoint(x: 16.5, y: 3))
                context.strokePath()
                context.setBlendMode(.normal)
                context.setLineWidth(1.4)
                context.move(to: CGPoint(x: 3.5, y: 15))
                context.addLine(to: CGPoint(x: 16.5, y: 3))
                context.strokePath()
            case .problem:
                // A filled dot in the corner.
                context.setBlendMode(.clear)
                context.fillEllipse(in: CGRect(x: 12.5, y: 10.5, width: 8, height: 8))
                context.setBlendMode(.normal)
                context.fillEllipse(in: CGRect(x: 14, y: 12, width: 5, height: 5))
            case .off, .on:
                break
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SuperSonic"
        return image
    }
}
