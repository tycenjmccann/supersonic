// The onboarding steps themselves: the three permissions, AWS sign-in,
// "say hello", and the page shown when nothing is left. The words on the
// permission steps change with what macOS has already been asked, because
// macOS shows its own prompt once only.
import SwiftUI

// MARK: - Microphone, Accessibility, Screen Recording

struct PermissionStep: View {
    @ObservedObject var model: OnboardingModel
    let step: OnboardingStep

    private var number: Int { (OnboardingStep.allCases.firstIndex(of: step) ?? 0) + 1 }
    private var waiting: Bool { model.waiting == step }
    private var askedBefore: Bool { model.askedBefore(step) }
    private var denied: Bool { step == .microphone && model.facts.microphone == .denied }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(eyebrow: "Step \(number) of \(OnboardingStep.allCases.count)", title: title, text: text)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    NumberedLine(number: index + 1, text: line)
                }
            }
            .padding(.top, 20)
            Spacer(minLength: 12)
            if waiting {
                WaitingLine(text: step == .microphone && !denied ? "Waiting for your answer to the macOS question." : "Waiting for the switch. This window comes back by itself.")
                    .padding(.bottom, step == .microphone ? 12 : 6)
                if step != .microphone {
                    // After a rebuild macOS can show an old SuperSonic in its list, switched on, that is not this one.
                    Text("Switch already on, and still waiting? Select SuperSonic in that list, remove it with the minus button, then press the button here again.")
                        .font(Theme.Typeface.text(11.5))
                        .foregroundStyle(Theme.Palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 15)
                        .padding(.bottom, 12)
                }
            }
            HStack(spacing: 10) {
                Button(button) { model.allow() }.buttonStyle(SonicButtonStyle())
                if step == .screenRecording && (askedBefore || waiting) {
                    // macOS only tells a running app about this permission after a restart.
                    Button("Reopen SuperSonic") { model.relaunch() }.buttonStyle(SonicButtonStyle(prominent: false))
                }
                Spacer()
                Button("Skip for now") { model.skip() }.buttonStyle(QuietButtonStyle())
            }
        }
    }

    private var title: String {
        switch step {
        case .microphone: return "Let it hear you"
        case .accessibility: return "Let it use your Mac"
        default: return "Let it see your screen"
        }
    }

    private var text: String {
        switch step {
        case .microphone:
            return "SuperSonic listens through the microphone while a session is on, and only then. Your voice goes to Amazon Bedrock in your own AWS account and nowhere else."
        case .accessibility:
            return "Accessibility is how SuperSonic reads the names of the buttons and fields in front of you, and how it clicks and types when you ask."
        default:
            return "Screen Recording lets SuperSonic take one picture of a window when you ask about something it cannot read as text. Nothing is recorded or kept."
        }
    }

    private var lines: [String] {
        switch step {
        case .microphone:
            return denied
                ? ["The microphone is switched off for SuperSonic.", "Open System Settings and turn on the switch next to SuperSonic."]
                : ["Press the button below.", "Answer Allow when macOS asks."]
        case .accessibility:
            return [
                "Press the button below. macOS adds SuperSonic to its Accessibility list and opens it.",
                "Turn on the switch next to SuperSonic.",
            ]
        default:
            return [
                "Press the button below. macOS adds SuperSonic to its Screen Recording list and opens it.",
                "Turn on the switch next to SuperSonic.",
                "macOS offers to quit and reopen SuperSonic: accept. Setup carries on from here.",
            ]
        }
    }

    private var button: String {
        switch step {
        case .microphone: return denied ? "Open System Settings" : "Allow Microphone"
        case .accessibility: return askedBefore ? "Open System Settings" : "Allow Accessibility"
        default: return askedBefore ? "Open System Settings" : "Allow Screen Recording"
        }
    }
}

// MARK: - AWS

struct AWSStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                eyebrow: "Step 4 of 5", title: "Sign in to AWS",
                text: "SuperSonic reaches Amazon Nova Sonic through the AWS sign-in that is already on this Mac. It stores the profile's name, never a key.")
            AWSChooser(model: model.aws, settings: model.settings).padding(.top, 20)
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                Button((model.aws.report?.found ?? true) ? "Continue" : "Continue Anyway") { model.confirmAWS() }
                    .buttonStyle(SonicButtonStyle())
                Spacer()
            }
        }
    }
}

// MARK: - Say hello

struct HelloStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                eyebrow: "Step 5 of 5", title: "Say hello",
                text: "Start a session and say hello. SuperSonic answers out loud, and its display appears on the screen your pointer is on.")
            VStack(alignment: .leading, spacing: 11) {
                ShortcutLine(caps: Keycaps(hotkey: model.settings.toggleHotkey), text: "starts and stops a session")
                ShortcutLine(caps: Keycaps(hotkey: model.settings.muteHotkey), text: "mutes the microphone")
                ShortcutLine(caps: EscapeTwice(), text: "stops whatever it is doing")
            }
            .padding(.top, 22)
            Spacer(minLength: 12)
            status.padding(.bottom, 12)
            HStack(spacing: 10) {
                switch model.hello {
                case .idle:
                    Button("Start and Say Hello") { model.sayHello() }.buttonStyle(SonicButtonStyle())
                case .running:
                    Button("Stop") { model.stopHello() }.buttonStyle(SonicButtonStyle(prominent: false))
                case .heard:
                    Button("Finish") { model.finish() }.buttonStyle(SonicButtonStyle())
                case .failed:
                    Button("Try Again") { model.sayHello() }.buttonStyle(SonicButtonStyle())
                    Button("Back to AWS Sign-In") { model.backToAWS() }.buttonStyle(SonicButtonStyle(prominent: false))
                }
                Spacer()
                if model.hello != .heard {
                    Button("Finish without trying") { model.finish() }.buttonStyle(QuietButtonStyle())
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.hello {
        case .idle:
            EmptyView()
        case let .running(words):
            WaitingLine(text: "\(words). Say hello.", tone: Theme.Palette.you)
        case .heard:
            WaitingLine(text: "It heard you. SuperSonic is ready.", tone: Theme.Palette.sonic)
        case let .failed(problem):
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Palette.alert)
                Text(problem)
                    .font(Theme.Typeface.text(12.5))
                    .foregroundStyle(Theme.Palette.ink)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.Palette.well))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.Palette.alert.opacity(0.5), lineWidth: 1))
        }
    }
}

struct ShortcutLine<Caps: View>: View {
    let caps: Caps
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            caps.frame(width: 84, alignment: .leading)
            Text(text).font(Theme.Typeface.text(13)).foregroundStyle(Theme.Palette.ink)
        }
    }
}

/// "Esc twice", drawn as two keycaps.
struct EscapeTwice: View {
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<2, id: \.self) { _ in
                Text("esc")
                    .font(Theme.Typeface.meta(10))
                    .foregroundStyle(Theme.Palette.ink)
                    .padding(.horizontal, 5)
                    .frame(minHeight: 20)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.Palette.well))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Escape twice")
    }
}

// MARK: - Nothing left to do

struct DoneStep: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepHeader(
                eyebrow: "All set", title: "Cleared for takeoff",
                text: "SuperSonic lives in the menu bar, at the top right of your screen. Everything else is one shortcut away.")
            VStack(alignment: .leading, spacing: 11) {
                ShortcutLine(caps: Keycaps(hotkey: model.settings.toggleHotkey), text: "starts and stops a session")
                ShortcutLine(caps: Keycaps(hotkey: model.settings.muteHotkey), text: "mutes the microphone")
                ShortcutLine(caps: EscapeTwice(), text: "stops whatever it is doing")
            }
            .padding(.top, 22)
            if !model.skipped.isEmpty {
                Text("Left for later: \(model.skipped.map(\.name).sorted().joined(separator: ", ")). Turn it on from the SuperSonic menu when you are ready.")
                    .font(Theme.Typeface.text(12.5))
                    .foregroundStyle(Theme.Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18)
            }
            Spacer(minLength: 12)
            HStack {
                Button("Done") { model.close() }.buttonStyle(SonicButtonStyle())
                Spacer()
            }
        }
    }
}
