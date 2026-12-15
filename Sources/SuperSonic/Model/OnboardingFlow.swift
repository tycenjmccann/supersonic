// Which onboarding step to show. The rule is one function of facts read
// fresh from macOS, never a remembered "current step":
//
//   the first permission that is still missing, then AWS sign-in, then
//   "say hello", then nothing.
//
// That one rule is what makes onboarding survive the relaunch macOS forces
// after Screen Recording is granted (it resumes at the first step still
// needed) and what guarantees a granted step is never shown again.
import Foundation

enum OnboardingStep: String, CaseIterable, Sendable {
    case microphone
    case accessibility
    case screenRecording
    case aws
    case hello

    static let permissions: [OnboardingStep] = [.microphone, .accessibility, .screenRecording]

    var isPermission: Bool { Self.permissions.contains(self) }

    /// Short name for the list of steps.
    var name: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .aws: return "AWS sign-in"
        case .hello: return "Say hello"
        }
    }
}

enum PermissionState: String, Sendable {
    case granted
    /// The user said no, or a policy forbids it. macOS will not ask again; only System Settings changes it.
    case denied
    case notAsked
}

/// Everything the rule needs, read at one moment.
struct OnboardingFacts: Equatable, Sendable {
    var microphone: PermissionState = .notAsked
    var accessibility = false
    var screenRecording = false
    /// The user has been through the AWS step and pressed Continue.
    var awsConfirmed = false
    /// Onboarding was completed once.
    var finished = false

    func granted(_ step: OnboardingStep) -> Bool {
        switch step {
        case .microphone: return microphone == .granted
        case .accessibility: return accessibility
        case .screenRecording: return screenRecording
        case .aws: return awsConfirmed
        case .hello: return finished
        }
    }

    var missingPermissions: [OnboardingStep] { OnboardingStep.permissions.filter { !granted($0) } }
}

enum OnboardingFlow {
    /// The step to show, or nil when there is nothing left to do.
    /// `skipped` holds steps the user chose to leave for later in this
    /// showing of the window; it is never stored, so they come back the next
    /// time the window opens.
    static func step(for facts: OnboardingFacts, skipped: Set<OnboardingStep> = []) -> OnboardingStep? {
        OnboardingStep.allCases.first { !facts.granted($0) && !skipped.contains($0) }
    }

    enum Mark: String, Sendable {
        case done
        case current
        case todo
        case skipped
    }

    /// The list down the side of the window.
    static func progress(for facts: OnboardingFacts, skipped: Set<OnboardingStep> = []) -> [(step: OnboardingStep, mark: Mark)] {
        let current = step(for: facts, skipped: skipped)
        return OnboardingStep.allCases.map { step in
            if facts.granted(step) { return (step, .done) }
            if step == current { return (step, .current) }
            if skipped.contains(step) { return (step, .skipped) }
            return (step, .todo)
        }
    }

    /// Should the app open onboarding by itself (at launch, or from the menu-bar icon)?
    /// Until it has been finished once: yes. Afterwards the menu offers it only when a permission has gone missing.
    static func opensByItself(_ facts: OnboardingFacts) -> Bool { !facts.finished }
}

/// Pulls the commands out of a sentence like "run `aws sso login --profile x`
/// or `aws configure`", so the window can show them as something to copy.
enum CommandText {
    static func commands(in message: String) -> [String] {
        let parts = message.components(separatedBy: "`")
        // Text between a pair of backticks sits at the odd positions; a last unpaired backtick is not a command.
        return parts.enumerated().compactMap { index, part in
            let command = part.trimmingCharacters(in: .whitespaces)
            return index % 2 == 1 && index < parts.count - 1 && !command.isEmpty ? command : nil
        }
    }

    /// The same sentence without the backticks, for plain display.
    static func plain(_ message: String) -> String { message.replacingOccurrences(of: "`", with: "") }
}
