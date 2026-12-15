// The onboarding window's contents: the brand and the list of steps down
// the left, the one step that is needed now on the right. Every step has a
// way forward that does not depend on macOS saying yes, so the window can
// never trap anyone.
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel

    static let size = CGSize(width: 760, height: 540)

    var body: some View {
        HStack(spacing: 0) {
            OnboardingRail(model: model).frame(width: 232)
            content
                .padding(.horizontal, 36)
                .padding(.top, 44)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.Palette.ground)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .microphone, .accessibility, .screenRecording: PermissionStep(model: model, step: model.step!)
        case .aws: AWSStep(model: model)
        case .hello: HelloStep(model: model)
        case nil: DoneStep(model: model)
        }
    }
}

// MARK: - The left side

struct OnboardingRail: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MachMark(lineWidth: 2.4).frame(width: 46, height: 46)
            DisplayText("SuperSonic", size: 17, tracking: 0.4)
                .foregroundStyle(Theme.brandBright)
                .padding(.top, 10)
            Text("You talk. Your Mac moves.")
                .font(Theme.Typeface.text(12.5))
                .foregroundStyle(Theme.Palette.onNight2)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 13) {
                ForEach(model.progress, id: \.step) { item in
                    RailRow(name: item.step.name, mark: item.mark)
                }
            }
            .padding(.top, 34)
            Spacer()
            Button("Quit SuperSonic") { model.quit() }
                .buttonStyle(QuietButtonStyle(color: Theme.Palette.onNight2))
                .padding(.leading, -6)
        }
        .padding(.leading, 26)
        .padding(.top, 44)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .bottomLeading) {
            // The cone again, huge and faint, flying in from the corner. A background, so its size does not push the layout about.
            MachMark(
                lineWidth: 1.5, colors: [Theme.Palette.youBright.opacity(0.16), Theme.Palette.sonicBright.opacity(0.30)], tipColor: .clear
            )
            .frame(width: 360, height: 360)
            .offset(x: -150, y: 96)
        }
        .background(LinearGradient(colors: [Theme.Palette.nightHigh, Theme.Palette.night], startPoint: .top, endPoint: .bottom))
        .clipped()
    }
}

struct RailRow: View {
    let name: String
    let mark: OnboardingFlow.Mark

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                switch mark {
                case .done:
                    Circle().fill(Theme.Palette.youBright)
                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .black)).foregroundStyle(Theme.Palette.night)
                case .current:
                    Circle().fill(Theme.brandBright)
                    Circle().fill(Theme.Palette.night).frame(width: 6, height: 6)
                case .todo:
                    Circle().strokeBorder(Theme.Palette.onNight2.opacity(0.55), lineWidth: 1.5)
                case .skipped:
                    Circle().strokeBorder(Theme.Palette.onNight2.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
                }
            }
            .frame(width: 16, height: 16)
            Text(name)
                .font(Theme.Typeface.text(13, mark == .current ? .semibold : .regular))
                .foregroundStyle(mark == .current ? Theme.Palette.onNight : Theme.Palette.onNight2)
            if mark == .skipped {
                Text("LATER").font(Theme.Typeface.meta(8.5)).foregroundStyle(Theme.Palette.onNight2.opacity(0.8))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(mark.rawValue)")
    }
}

// MARK: - Pieces every step uses

struct StepHeader: View {
    let eyebrow: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow.uppercased())
                .font(Theme.Typeface.meta(10))
                .tracking(1)
                .foregroundStyle(Theme.Palette.sonic)
            DisplayText(title, size: 22, tracking: 0.2)
                .foregroundStyle(Theme.Palette.ink)
                .padding(.top, 10)
            Text(text)
                .font(Theme.Typeface.text(14))
                .foregroundStyle(Theme.Palette.ink2)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
        }
    }
}

struct NumberedLine: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(Theme.Typeface.meta(10.5))
                .foregroundStyle(Theme.Palette.you)
                .frame(width: 19, height: 19)
                .background(Circle().strokeBorder(Theme.Palette.you.opacity(0.55), lineWidth: 1.2))
            Text(text)
                .font(Theme.Typeface.text(13))
                .foregroundStyle(Theme.Palette.ink)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A line under the buttons that says what is being waited for.
struct WaitingLine: View {
    let text: String
    var tone: Color = Theme.Palette.you

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tone).frame(width: 7, height: 7)
            Text(text).font(Theme.Typeface.text(12.5, .medium)).foregroundStyle(Theme.Palette.ink2)
        }
    }
}
