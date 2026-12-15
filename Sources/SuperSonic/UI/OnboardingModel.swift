// The state behind the onboarding window. It never stores "which step am I
// on": the step is worked out by OnboardingFlow from what macOS says right
// now, every time anything changes. See OnboardingFlow for why.
import Foundation
import SuperSonicTypes

/// AWS profile and Region, with a check of whether a sign-in exists. Used by onboarding and by Settings.
@MainActor
final class AWSChoiceModel: ObservableObject {
    @Published private(set) var profiles: [String] = []
    @Published private(set) var report: SignInReport?
    @Published private(set) var checking = false

    let settings: AppSettings
    private let checker: AWSSignInChecking
    private var checkNumber = 0

    init(settings: AppSettings, checker: AWSSignInChecking) {
        self.settings = settings
        self.checker = checker
    }

    /// For pictures and tests: a finished check, without waiting for one.
    func show(profiles: [String], report: SignInReport?) {
        self.profiles = profiles
        self.report = report
        checking = false
    }

    func load() {
        profiles = checker.profileNames()
        // A profile that has since been removed from this Mac cannot be the choice.
        if let chosen = settings.awsProfile, !profiles.contains(chosen) { settings.awsProfile = nil }
        check()
    }

    func choose(profile: String?) {
        settings.awsProfile = profile
        check()
    }

    func choose(region: String) {
        guard Catalog.isRegion(region) else { return }
        // The sign-in does not depend on the Region, so there is nothing to check again.
        settings.awsRegion = region
    }

    func check() {
        checkNumber += 1
        let mine = checkNumber
        let asked = settings.aws
        checking = true
        Task {
            let found = await checker.check(asked)
            // Only the answer to the latest question counts.
            guard mine == checkNumber else { return }
            report = found
            checking = false
        }
    }
}

@MainActor
final class OnboardingModel: ObservableObject {
    enum Hello: Equatable {
        case idle
        /// A session is on; the words say what it is doing ("Listening").
        case running(String)
        case heard
        case failed(String)
    }

    @Published private(set) var facts = OnboardingFacts()
    /// Nil when nothing is left to do.
    @Published private(set) var step: OnboardingStep?
    @Published private(set) var skipped: Set<OnboardingStep> = []
    /// The permission macOS has been asked for and has not answered yet.
    @Published private(set) var waiting: OnboardingStep?
    @Published private(set) var hello: Hello = .idle

    let settings: AppSettings
    let aws: AWSChoiceModel
    private let permissions: PermissionsProviding

    /// A permission was answered: bring the window (and the app) back to the front.
    var onAnswered: (() -> Void)?
    var onStartSession: (() -> Void)?
    var onStopSession: (() -> Void)?
    var onClose: (() -> Void)?
    var onRelaunch: (() -> Void)?
    var onQuit: (() -> Void)?
    /// How long after asking macOS before its Settings page is opened. Zero opens it at once (tests).
    var settingsDelay: TimeInterval = 0.8

    init(settings: AppSettings, permissions: PermissionsProviding, checker: AWSSignInChecking) {
        self.settings = settings
        self.permissions = permissions
        aws = AWSChoiceModel(settings: settings, checker: checker)
        refresh()
    }

    /// The window is opening: steps skipped last time are offered again.
    func begin() {
        skipped = []
        waiting = nil
        hello = .idle
        refresh()
    }

    /// Read the facts again and work out the step. Called on a timer while the window is open.
    func refresh() {
        let before = step
        let wasGranted = before.map(facts.granted) ?? true
        let now = OnboardingFacts(
            microphone: permissions.microphone, accessibility: permissions.accessibility,
            screenRecording: permissions.screenRecording, awsConfirmed: settings.awsConfirmed, finished: settings.onboardingFinished)
        // Assigned only when different: this runs on a timer, and an unchanged window should not be redrawn
        // (an open menu in it would be disturbed).
        if now != facts { facts = now }
        let next = OnboardingFlow.step(for: now, skipped: skipped)
        if next != step { step = next }
        if let waiting, facts.granted(waiting) { self.waiting = nil }
        if step == .aws && before != .aws { aws.load() }
        // The step on screen was a permission and has just been granted, here or in System Settings.
        if let before, before.isPermission, !wasGranted, facts.granted(before) { onAnswered?() }
    }

    var progress: [(step: OnboardingStep, mark: OnboardingFlow.Mark)] { OnboardingFlow.progress(for: facts, skipped: skipped) }

    /// True when macOS has already shown its prompt for this permission once: from then on only its Settings page changes it.
    func askedBefore(_ step: OnboardingStep) -> Bool { settings.asked(step) }

    // MARK: Permission steps

    /// The main button of a permission step.
    func allow() {
        guard let step, step.isPermission else { return }
        waiting = step
        if step == .microphone {
            if facts.microphone == .denied {
                // macOS asks for the microphone once. After a "no", only its Settings page can change it.
                permissions.openSettings(step)
                return
            }
            settings.markAsked(step)
            permissions.ask(step) { [weak self] _ in
                guard let self else { return }
                self.waiting = nil
                self.refresh()  // brings the window back itself when the answer was yes
                // After a no the step has not changed, but the macOS question took the front: come back all the same.
                if self.step == .microphone { self.onAnswered?() }
            }
            return
        }
        // Ask first: that is what lists SuperSonic in System Settings with a switch. Then open the page with the switch.
        settings.markAsked(step)
        permissions.ask(step) { [weak self] granted in
            if granted { self?.refresh() }
        }
        guard !facts.granted(step) else { return }
        if settingsDelay <= 0 {
            permissions.openSettings(step)
        } else {
            Timer.scheduledTimer(withTimeInterval: settingsDelay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.waiting == step else { return }
                    self.permissions.openSettings(step)
                }
            }
        }
    }

    /// Leave this step for later, so one "no" can never trap the user in the window.
    func skip() {
        guard let step else { return }
        skipped.insert(step)
        waiting = nil
        refresh()
    }

    func relaunch() { onRelaunch?() }
    func quit() { onQuit?() }

    // MARK: AWS

    func confirmAWS() {
        settings.awsConfirmed = true
        refresh()
    }

    func backToAWS() {
        onStopSession?()
        hello = .idle
        settings.awsConfirmed = false
        skipped.remove(.aws)
        refresh()
    }

    // MARK: Say hello

    func sayHello() {
        hello = .running("Connecting")
        onStartSession?()
    }

    func stopHello() {
        onStopSession?()
        hello = .idle
    }

    /// The agent's status, while the "say hello" step is showing.
    func agentChanged(_ status: AgentStatus) {
        guard step == .hello, hello != .idle, hello != .heard else { return }
        let display = HUDDisplay(status: status)
        if display.phase == .error {
            hello = .failed(display.lines.first?.text ?? "The session stopped.")
        } else if !status.heard.isEmpty || status.phase == .speaking {
            hello = .heard
        } else if status.phase == .off {
            hello = .idle
        } else {
            hello = .running(display.title.capitalized)
        }
    }

    /// Onboarding is complete. From here on the menu-bar icon opens the menu only.
    func finish() {
        settings.onboardingFinished = true
        refresh()
    }

    func close() { onClose?() }
}
