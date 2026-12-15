// The wake behind the nose. The display reads as a craft flying to the
// right, so direction carries meaning:
//   - the user's voice enters at the tail and travels TOWARD the nose;
//   - SuperSonic's voice leaves the nose and streams AWAY from it.
// Each other state has its own motion, so the state can be read from across
// a room without reading the word.
import SwiftUI

struct WaveformView: View {
    let mode: WaveMode
    let tone: Tone
    let levels: LevelHistory
    /// Seconds, from any steady clock. A fixed value gives a still picture.
    let time: Double

    private static let pitch: CGFloat = 6.4
    private static let barWidth: CGFloat = 3.0
    /// How far the bars lean forward: the same lean as the display type.
    private static let lean: CGFloat = 0.20
    private static let rest: CGFloat = 3.0

    var body: some View {
        Canvas { context, size in
            let overhang = Self.lean * size.height / 2
            let count = max(1, Int((size.width - overhang * 2) / Self.pitch))
            let middle = size.height / 2
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: tone.colors), startPoint: CGPoint(x: 0, y: middle), endPoint: CGPoint(x: size.width, y: middle))
            let style = StrokeStyle(lineWidth: Self.barWidth, lineCap: .round)
            for index in 0..<count {
                let bar = self.bar(index, of: count)
                let height = Self.rest + (size.height - Self.rest) * min(1, max(0, bar.height))
                let half = max(0, height - Self.barWidth) / 2
                let x = overhang + Self.barWidth / 2 + CGFloat(index) * Self.pitch
                var path = Path()
                // One leaning stroke with round ends per bar.
                path.move(to: CGPoint(x: x + Self.lean * half, y: middle - half))
                path.addLine(to: CGPoint(x: x - Self.lean * half, y: middle + half))
                var layer = context
                layer.opacity = bar.opacity
                layer.stroke(path, with: shading, style: style)
            }
        }
        .accessibilityHidden(true)
    }

    /// Height 0...1 and opacity of one bar. Index 0 is the tail; the last index is beside the nose.
    private func bar(_ index: Int, of count: Int) -> (height: CGFloat, opacity: Double) {
        let i = Double(index)
        let fromNose = count - 1 - index
        switch mode {
        case .flat:
            return (0, 0.45)
        case .idle:
            // A slow ripple toward the nose. A little of the microphone shows through, so the user can see it is live.
            let ripple = 0.5 + 0.5 * sin(i * 0.42 - time * 2.0)
            let heard = Self.shape(sample(levels.mic, index)) * 0.6
            return (CGFloat(0.10 * ripple + heard), 0.55 + 0.35 * ripple)
        case .mic:
            return (CGFloat(Self.shape(sample(levels.mic, index))), 0.55 + 0.45 * Double(index) / Double(max(1, count - 1)))
        case .speaker:
            return (CGFloat(Self.shape(sample(levels.speaker, fromNose))), 1.0 - 0.5 * Double(fromNose) / Double(max(1, count - 1)))
        case .scan:
            // One band crossing from tail to nose, again and again.
            let span = Double(count) + 10
            let position = (time * 0.85).truncatingRemainder(dividingBy: 1) * span - 5
            let near = exp(-pow(i - position, 2) / 10)
            return (CGFloat(0.72 * near), 0.35 + 0.65 * near)
        case .shimmer:
            // Two waves beating against each other: busy, but going nowhere.
            let fast = 0.5 + 0.5 * sin(i * 0.55 - time * 5.2)
            let slow = 0.55 + 0.45 * sin(i * 0.13 + time * 1.4)
            return (CGFloat(0.08 + 0.5 * fast * slow), 0.5 + 0.5 * fast)
        case .streak:
            // Short pulses racing to the nose: something is being done.
            var strongest = 0.0
            for packet in 0..<3 {
                let position = (time * 1.5 + Double(packet) / 3).truncatingRemainder(dividingBy: 1) * (Double(count) + 6) - 3
                strongest = max(strongest, exp(-pow(i - position, 2) / 3.5))
            }
            return (CGFloat(0.06 + 0.8 * strongest), 0.4 + 0.6 * strongest)
        }
    }

    private func sample(_ track: LevelTrack, _ index: Int) -> Float {
        track.samples.indices.contains(index) ? track.samples[index] : 0
    }

    /// Quiet speech still moves the bars: lift the low end.
    private static func shape(_ level: Float) -> Double { pow(Double(max(0, min(1, level))), 0.6) }
}
