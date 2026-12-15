// The on-screen display. Two pieces:
//   - the pill: the state in one or two words, the waveform, and the nose
//     with the moving mark. It is the whole display while nothing is said.
//   - the caption sheet: what the user said, what SuperSonic is saying and
//     what it is doing. It hangs below the pill in the upper half of the
//     screen and stands above it in the lower half.
// Only the waveform and the nose are redrawn every frame; the words are
// laid out again only when they change.
import SwiftUI
import SuperSonicTypes

/// What drives the motion: the running clock, or one frozen moment for a picture.
enum HUDClock: Equatable {
    case live(paused: Bool)
    case fixed(Double)
}

struct HUDActions {
    var toggle: () -> Void = {}
    var mute: () -> Void = {}
    var type: () -> Void = {}
}

@MainActor
final class HUDModel: ObservableObject {
    @Published var display: HUDDisplay
    @Published var captionsBelow = true
    @Published var clock: HUDClock = .live(paused: true)
    /// Where the pill's buttons are, measured from the top left of the window. The panel needs it to tell a click from a drag.
    var controlsFrame = CGRect.zero
    /// Where the drawn pieces (the pill, the caption sheet) are, measured the same way. The rest of the window is clear.
    var cardFrames: [CGRect] = []
    let levels: LevelHistory
    var actions = HUDActions()

    init(display: HUDDisplay, levels: LevelHistory) {
        self.display = display
        self.levels = levels
    }
}

/// The live display, as it sits in its panel.
struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        HUDCard(
            display: model.display, levels: model.levels, clock: model.clock, captionsBelow: model.captionsBelow,
            actions: model.actions
        )
        // Words change at once, with no cross-fade: two sentences half-drawn over each other read as a smear,
        // and a display called SuperSonic should not be seen catching up.
        .onPreferenceChange(ControlsFrameKey.self) { frame in
            MainActor.assumeIsolated { model.controlsFrame = frame }
        }
        .onPreferenceChange(CardFramesKey.self) { frames in
            MainActor.assumeIsolated { model.cardFrames = frames }
        }
    }
}

struct ControlsFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0 { value = next }
    }
}

struct CardFramesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

extension View {
    /// Reports this view's frame in the display's window as one of its drawn pieces.
    func reportingCardFrame() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: CardFramesKey.self, value: [proxy.frame(in: .named(HUDCard.space))])
            })
    }
}

/// Runs its content against a clock: every frame when live, once when fixed.
struct Ticking<Content: View>: View {
    let clock: HUDClock
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        switch clock {
        case let .fixed(time):
            content(time)
        case let .live(paused):
            // Reduce Motion keeps the levels (they are information) but stops the decorative flow.
            // 30 frames a second: the levels arrive at that rate, and it halves the work of 60.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
                content(Theme.Motion.reduce ? 0 : context.date.timeIntervalSinceReferenceDate)
            }
        }
    }
}

struct HUDCard: View {
    let display: HUDDisplay
    let levels: LevelHistory
    let clock: HUDClock
    var captionsBelow = true
    var actions = HUDActions()

    var body: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.gap) {
            if captionsBelow {
                pill
                captions
            } else {
                captions
                pill
            }
        }
        .frame(
            width: HUDMetrics.pill.width, height: HUDMetrics.pill.height + HUDMetrics.gap + HUDMetrics.captions,
            alignment: captionsBelow ? .topLeading : .bottomLeading
        )
        .padding(HUDMetrics.pad)
        .coordinateSpace(name: Self.space)
    }

    static let space = "hud"

    // MARK: Pill

    private var pill: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    DisplayText(display.title, size: 12)
                        .foregroundStyle(titleStyle)
                    if display.muted && display.title != "MUTED" {
                        Text("MIC OFF")
                            .font(Theme.Typeface.meta(9))
                            .foregroundStyle(Theme.Palette.alert)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.Palette.alert.opacity(0.6), lineWidth: 1))
                    }
                    Spacer(minLength: 6)
                    controls
                }
                .frame(height: 22)
                Ticking(clock: clock) { time in
                    WaveformView(mode: display.wave, tone: display.tone, levels: levels, time: time)
                }
                .frame(height: 22)
            }
            .padding(.leading, 18)
            Ticking(clock: clock) { time in
                NoseView(display: display, levels: levels, time: time)
            }
            .frame(width: 50, height: 50)
            .padding(.trailing, 9)
        }
        .frame(width: HUDMetrics.pill.width, height: HUDMetrics.pill.height)
        .background(
            // The shadows sit on the still shape, not on the pill with its moving waveform: a shadow of something
            // that changes every frame has to be blurred again every frame.
            PillShape().fill(Theme.Palette.surface)
                .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
                // A wash of the state's colour under the pill: the state can be told from across a room.
                .shadow(color: display.tone == .quiet ? .clear : display.tone.accent.opacity(0.22), radius: 16, y: 6)
        )
        .overlay(PillShape().strokeBorder(Theme.Palette.hairline, lineWidth: 1))
        .reportingCardFrame()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SuperSonic, \(display.title.lowercased())")
    }

    private var titleStyle: AnyShapeStyle {
        switch display.tone {
        case .both: return AnyShapeStyle(Theme.brand)
        case .quiet: return AnyShapeStyle(Theme.Palette.ink2)
        default: return AnyShapeStyle(display.tone.accent)
        }
    }

    private var controls: some View {
        HStack(spacing: 5) {
            HUDButton(symbol: "keyboard", label: "Type a request", action: actions.type)
            HUDButton(
                symbol: display.muted ? "mic.slash.fill" : "mic.fill", label: display.muted ? "Turn the microphone on" : "Mute the microphone",
                tint: display.muted ? Theme.Palette.alert : nil, action: actions.mute)
            HUDButton(
                symbol: display.running ? "stop.fill" : "play.fill", label: display.running ? "Stop" : "Start", action: actions.toggle)
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ControlsFrameKey.self, value: proxy.frame(in: .named(Self.space)))
            })
    }

    // MARK: Captions

    @ViewBuilder private var captions: some View {
        if !display.lines.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(display.lines.enumerated()), id: \.offset) { _, line in
                    CaptionRow(line: line)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            // Stops where the nose begins, so the pill's point stays the leading edge of the whole shape.
            .frame(width: HUDMetrics.pill.width - HUDMetrics.pill.height / 2, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.Palette.surface)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            )
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1))
            .reportingCardFrame()
        }
    }
}

/// Square tail, round nose: the outline of something built to go one way.
struct PillShape: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        return UnevenRoundedRectangle(
            topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: r.height / 2, topTrailingRadius: r.height / 2,
            style: .continuous
        ).path(in: r)
    }

    func inset(by amount: CGFloat) -> PillShape { PillShape(inset: inset + amount) }
}

struct CaptionRow: View {
    let line: CaptionLine

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let tag {
                Text(tag)
                    .font(Theme.Typeface.meta(9))
                    .foregroundStyle(tagColor)
                    .frame(width: 38, alignment: .leading)
            }
            Text(line.text)
                .font(font)
                .foregroundStyle(textColor)
                .lineLimit(lines)
                .truncationMode(.tail)
                // A piece of speech a little too long for its three lines shrinks slightly rather than losing words.
                .minimumScaleFactor(line.leads && line.kind == .sonic ? 0.85 : 1)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var font: Font {
        guard line.leads else { return Theme.Typeface.text(12) }
        // A failure may be long (it says what to run): a size smaller, so all of it fits.
        return line.kind == .error ? Theme.Typeface.text(13, .medium) : Theme.Typeface.text(14, .medium)
    }

    /// The leading line gets the room; what the agent says and what went wrong get the most.
    private var lines: Int {
        guard line.leads else { return 1 }
        switch line.kind {
        case .error: return 5
        case .sonic: return 3
        default: return 2
        }
    }

    private var tag: String? {
        switch line.kind {
        case .you: return "YOU"
        case .sonic: return "SONIC"
        case .doing: return "DOING"
        case .notice: return "NOTE"
        case .hint, .error: return nil
        }
    }

    private var tagColor: Color {
        switch line.kind {
        case .you: return Theme.Palette.you
        case .sonic, .doing: return Theme.Palette.sonic
        default: return Theme.Palette.alert
        }
    }

    private var textColor: Color {
        switch line.kind {
        case .hint: return Theme.Palette.ink2
        case .notice: return Theme.Palette.alert
        default: return line.leads ? Theme.Palette.ink : Theme.Palette.ink2
        }
    }
}

/// A small round button on the pill. Drawn by hand so it looks the same in a window that never has the keyboard.
struct HUDButton: View {
    let symbol: String
    let label: String
    var tint: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint ?? Theme.Palette.ink2)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.Palette.well))
                .overlay(Circle().strokeBorder((tint ?? Theme.Palette.ink3).opacity(tint == nil ? 0.25 : 0.7), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
