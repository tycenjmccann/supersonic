// The nose of the display: the shock-cone mark, alive. Waves stream off
// the tip while SuperSonic talks or works, are drawn in toward it while the
// user talks, drift while it waits, and hold still when it is off.
import SwiftUI

struct NoseView: View {
    let display: HUDDisplay
    let levels: LevelHistory
    let time: Double

    private var level: Double {
        switch display.wave {
        case .mic: return Double(levels.mic.latest)
        case .speaker: return Double(levels.speaker.latest)
        case .idle: return Double(levels.mic.latest) * 0.5
        default: return 0
        }
    }

    var body: some View {
        ZStack {
            // The glow: a still, blurred disc whose strength follows the voice. Only its opacity changes from
            // frame to frame, which costs nothing; a shadow on the moving mark would be blurred again each frame.
            Circle().fill(display.tone.accent)
                .blur(radius: 7)
                .padding(-3)
                .opacity(display.wave == .flat ? 0 : 0.28 + 0.4 * level)
            Circle().fill(Theme.Palette.well)
            Canvas { context, size in
                context.clip(to: Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)))
                // A little larger than the nose, so the oldest wave runs off its edge: the mark fills the circle.
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: -size.width * 0.07, dy: -size.height * 0.07)
                    .offsetBy(dx: -size.width * 0.03, dy: 0)
                let shading = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: display.tone.colors), startPoint: CGPoint(x: rect.minX, y: rect.midY),
                    endPoint: CGPoint(x: rect.maxX, y: rect.midY))
                let width = 1.5 + 1.3 * level
                for ring in rings() {
                    var layer = context
                    layer.opacity = ring.opacity
                    layer.stroke(MachCone.ringPath(ring.age, in: rect), with: shading, lineWidth: width)
                }
                var cone = context
                cone.opacity = display.wave == .flat ? 0.3 : 0.5
                cone.stroke(
                    MachCone.conePath(in: rect), with: shading,
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                context.fill(
                    MachCone.tipPath(in: rect, radius: 0.07 + 0.03 * level),
                    with: .color(display.wave == .flat ? display.tone.accent.opacity(0.7) : display.tone.accent))
            }
            if display.wave == .shimmer {
                // A short arc circling the rim: working, not waiting.
                Circle()
                    .trim(from: 0, to: 0.22)
                    .stroke(Theme.brand, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.radians(time * 4.2))
                    .padding(1)
            }
            Circle().strokeBorder(display.tone.gradient, lineWidth: 1.5).opacity(display.wave == .shimmer ? 0.35 : 1)
        }
        .accessibilityHidden(true)
    }

    /// The waves to draw: how old each is (0 at the tip, 1 at the far end) and how strongly to draw it.
    private func rings() -> [(age: CGFloat, opacity: Double)] {
        let count = 4
        func flowing(speed: Double, inward: Bool) -> [(age: CGFloat, opacity: Double)] {
            (0..<count).map { index in
                var age = (time * speed + Double(index) / Double(count)).truncatingRemainder(dividingBy: 1)
                if age < 0 { age += 1 }
                if inward { age = 1 - age }
                // Born faint at the tip, gone by the far end, so the loop has no seam.
                return (CGFloat(age), pow(sin(.pi * age), 0.7))
            }
        }
        switch display.wave {
        case .flat:
            return MachCone.stillRings.map { ($0, 0.38) }
        case .idle:
            return flowing(speed: 0.16, inward: false)
        case .mic:
            return flowing(speed: 0.9, inward: true)
        case .speaker:
            return flowing(speed: 1.0, inward: false)
        case .streak:
            return flowing(speed: 1.9, inward: false)
        case .scan:
            // The waves light up one after another, from the tip outward.
            return MachCone.stillRings.enumerated().map { index, age in
                (age, 0.2 + 0.8 * max(0, sin(time * 5 - Double(index) * 1.2)))
            }
        case .shimmer:
            return MachCone.stillRings.enumerated().map { index, age in
                (age, 0.45 + 0.35 * sin(time * 3 + Double(index) * 2.1))
            }
        }
    }
}
