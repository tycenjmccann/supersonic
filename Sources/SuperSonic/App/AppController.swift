// Ties the app together: one agent driver, and around it the display, the
// highlight, the menu-bar item, the shortcuts, onboarding and Settings.
// Each of those knows nothing of the others; they meet here.
import AppKit
import Combine
import SuperSonicTypes

@MainActor
final class AppController {
    let settings: AppSettings
    let driver: AgentDriver
    let hud: HUDController
    let highlight = HighlightController()
    let onboarding: OnboardingWindowController
    let settingsWindow: SettingsWindowController
    let typePanel = TypePanelController()
    /// Nil in a smoke run that stays out of sight.
    private(set) var statusItem: StatusItemController?
    private let hotkeys = HotkeyCenter()
    private let environment: AppEnvironment
    /// Why a global shortcut is not working, in plain words. Shown at the top of the menu.
    private(set) var hotkeyProblem: String?
    private var subscriptions = Set<AnyCancellable>()
    private var quitting = false
    private var keyWatch: Timer?
    /// Keeps the caption in step with the voice.
    private var pacer = SpeechPacer()
    /// Keeps the display steady through a string of quick steps.
    private var hold = DisplayHold()
    private var lastStatus = AgentStatus()
    private var lastCaption = ""
    /// For the smoke runs: every status the app shows, after the app has acted on it.
    var onStatus: ((AgentStatus) -> Void)?

    init(environment: AppEnvironment) {
        self.environment = environment
        let settings = AppSettings(store: environment.store)
        self.settings = settings
        driver = AgentDriver(config: { settings.session }, make: environment.makeAgent)
        let display = HUDDisplay(status: AgentStatus(), toggle: settings.toggleHotkey, mute: settings.muteHotkey)
        hud = HUDController(model: HUDModel(display: display, levels: driver.levels), settings: settings)
        onboarding = OnboardingWindowController(
            model: OnboardingModel(settings: settings, permissions: environment.permissions, checker: environment.signIn))
        settingsWindow = SettingsWindowController(settings: settings, checker: environment.signIn)
        hotkeyProblem = settings.hotkeyProblem

        if environment.showsInterface {
            let item = StatusItemController(state: { [unowned self] in self.menuState() }, perform: { [unowned self] in self.perform($0) })
            // Until onboarding is finished, the menu-bar icon brings its window back, so it cannot be lost.
            item.onOpen = { [unowned self] in
                if OnboardingFlow.opensByItself(self.facts()) { self.onboarding.present(activate: false) }
            }
            statusItem = item
        } else {
            hud.staysOffScreen = true
            highlight.staysOffScreen = true
        }

        // A session log, when the user has asked for one. Asked at every Start, so the switch counts at once.
        let folder = environment.logFolder
        let standIn = environment.standIn
        driver.makeLog = { config in
            guard settings.sessionLogIsOn else { return nil }
            return SessionLog.start(
                in: folder,
                header: SessionLogFormat.Header(
                    started: Date(), version: AppInfo.version, region: config.aws.region, voiceModel: ModuleFacts.voiceModel,
                    voice: config.voice, visionModel: config.visionModel ?? "\(ModuleFacts.defaultVisionModel) (automatic)",
                    standIn: standIn))
        }

        driver.onChange = { [unowned self] status in self.statusChanged(status) }
        hud.onTick = { [unowned self] in self.keepPace() }
        hud.model.actions = HUDActions(
            toggle: { [unowned self] in self.toggle() }, mute: { [unowned self] in self.driver.toggleMute() },
            type: { [unowned self] in self.typePanel.present() })
        typePanel.onSend = { [unowned self] text in self.send(text) }

        let model = onboarding.model
        // "Say hello" starts a session even if the microphone step was skipped: the failure is then shown in that step.
        model.onStartSession = { [unowned self] in self.start(checkingMicrophone: false) }
        model.onStopSession = { [unowned self] in self.driver.stop() }
        model.onRelaunch = { [unowned self] in self.relaunch() }
        model.onQuit = { [unowned self] in self.quit() }
        settingsWindow.onSetup = { [unowned self] in self.onboarding.present() }

        // @Published tells its listeners just before the value changes; wait a turn so the new value is the one read.
        settings.$placement.dropFirst().receive(on: DispatchQueue.main).sink { [unowned self] _ in self.hud.placementChanged() }
            .store(in: &subscriptions)
    }

    func launch() {
        registerHotkeys()
        environment.escape.onDoubleEscape = { [unowned self] in self.driver.halt() }
        environment.escape.start()
        // First launch, or a relaunch part-way through (macOS restarts the app when Screen Recording is granted):
        // onboarding opens at the first step still needed.
        if environment.opensOnboarding, OnboardingFlow.opensByItself(facts()) { onboarding.present() }
    }

    // MARK: Actions

    func perform(_ action: MenuAction) {
        switch action {
        case .toggle: toggle()
        case .mute: driver.toggleMute()
        case .type: typePanel.present()
        case .setup: onboarding.present()
        case .settings: settingsWindow.present()
        case .logs: showLogs()
        case .quit: quit()
        }
    }

    func toggle() {
        if driver.isRunning { driver.stop() } else { start() }
    }

    /// Start a session. False when it was not started because the microphone is not allowed yet.
    @discardableResult
    func start(checkingMicrophone: Bool = true) -> Bool {
        guard !driver.isRunning else { return true }
        // Without the microphone a real session cannot hear anything: go and fix that instead of failing.
        if checkingMicrophone, !environment.standIn, environment.permissions.microphone != .granted {
            // (Not in a smoke run: there no window that takes the keyboard is ever opened.)
            if environment.opensOnboarding { onboarding.present() }
            return false
        }
        driver.start()
        if environment.standIn { driver.note("Scripted stand-in: nothing is heard or done.", seconds: 4) }
        return true
    }

    /// A typed request. Starts a session first when none is running.
    func send(_ text: String) {
        guard start() else { return }
        driver.send(text: text)
    }

    /// Opens the folder of session logs in Finder.
    func showLogs() {
        let folder = environment.logFolder
        if !FileManager.default.fileExists(atPath: folder.path), settings.sessionLogIsOn {
            // Logging is on but no session has run yet: make the folder (private to the user) so there is something to open.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        NSWorkspace.shared.open(folder)
    }

    /// The app was opened again while already running (double-clicked in Finder): show something, so it does not look dead.
    func reopened() {
        if OnboardingFlow.opensByItself(facts()) || !facts().missingPermissions.isEmpty {
            onboarding.present()
        } else {
            settingsWindow.present()
        }
    }

    /// Quit, within a second, whatever the agent or the audio is doing.
    func quit() {
        guard !quitting else { return }
        quitting = true
        QuitGuard.arm()
        hud.hide()
        highlight.follow(target: nil, running: false)
        typePanel.close()
        onboarding.close()
        settingsWindow.close()
        hotkeys.unregisterAll()
        keyWatch?.invalidate()
        environment.escape.stop()
        Task {
            // The polite way: let the session close its stream. QuitGuard ends the process if this takes too long.
            await driver.shutdown()
            exit(0)
        }
    }

    /// Start a fresh copy of the app, then quit this one. For the Screen Recording step, when macOS did not do it itself.
    func relaunch() {
        let process = Process()
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", bundle.path]
        } else {
            // Run straight from the build folder during development.
            process.executableURL = Bundle.main.executableURL
            process.arguments = Array(CommandLine.arguments.dropFirst())
        }
        try? process.run()
        quit()
    }

    // MARK: State

    func facts() -> OnboardingFacts {
        OnboardingFacts(
            microphone: environment.permissions.microphone, accessibility: environment.permissions.accessibility,
            screenRecording: environment.permissions.screenRecording, awsConfirmed: settings.awsConfirmed,
            finished: settings.onboardingFinished)
    }

    func display(for status: AgentStatus) -> HUDDisplay {
        HUDDisplay(status: status, toggle: settings.toggleHotkey, mute: settings.muteHotkey)
    }

    func menuState() -> MenuState {
        let facts = facts()
        return MenuState(
            display: display(for: driver.status), toggle: settings.toggleHotkey, mute: settings.muteHotkey,
            onboardingFinished: facts.finished, missingPermissions: facts.missingPermissions, hotkeyProblem: hotkeyProblem,
            showsLogs: MenuModel.showsLogs(loggingOn: settings.sessionLogIsOn, folderExists: FileManager.default.fileExists(atPath: environment.logFolder.path)))
    }

    private func statusChanged(_ status: AgentStatus) {
        guard !quitting else { return }
        lastStatus = status
        pacer.update(saying: status.saying, now: Self.uptime)
        let display = display(for: steadied(status))
        lastCaption = display.lines.first?.text ?? ""
        hud.update(display)
        highlight.follow(target: HUDDisplay.target(for: status), running: display.running)
        statusItem?.setGlyph(StatusItemController.glyph(for: display))
        onboarding.model.agentChanged(status)
        watchForHiddenKeys(display.running)
        onStatus?(status)
    }

    /// The status with `saying` cut down to the piece of the reply the voice is on now.
    private func paced(_ status: AgentStatus) -> AgentStatus {
        var shown = status
        // While it speaks, the piece the voice is on; afterwards, the last thing it said.
        shown.saying = status.phase == .speaking ? pacer.caption(at: Self.uptime) : pacer.ending
        return shown
    }

    /// What the display shows for a status: the caption in step with the voice, and a step that has just ended
    /// kept a moment longer so the display does not flicker between steps.
    private func steadied(_ status: AgentStatus) -> AgentStatus {
        hold.shown(for: paced(status), now: Self.uptime)
    }

    /// Thirty times a second, for what changes with time alone: has the voice moved on to the next piece of what
    /// it is saying, or has a step been kept on the display long enough?
    private func keepPace() {
        guard !quitting, lastStatus.phase == .speaking || hold.isHolding else { return }
        let display = display(for: steadied(lastStatus))
        guard display != hud.model.display else { return }
        lastCaption = display.lines.first?.text ?? ""
        hud.update(display)
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// While a password field has the keyboard, macOS hides every key from watchers, so Esc twice cannot be
    /// seen. Looked at once a second during a session, and said on the display while it lasts.
    private func watchForHiddenKeys(_ running: Bool) {
        guard running else {
            keyWatch?.invalidate()
            keyWatch = nil
            return
        }
        guard keyWatch == nil else { return }
        keyWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.environment.escape.cannotSeeKeys else { return }
                self.driver.note(Self.hiddenKeysNotice(self.settings.toggleHotkey), seconds: 1.6)
            }
        }
    }

    static func hiddenKeysNotice(_ toggle: Hotkey) -> String {
        "A password field has the keyboard, so Esc twice cannot be seen. \(toggle.display) still stops SuperSonic."
    }

    private func registerHotkeys() {
        guard environment.registersHotkeys else { return }
        var problems: [String] = []
        if let problem = hotkeys.register(settings.toggleHotkey, action: { [unowned self] in self.toggle() }) { problems.append(problem) }
        if let problem = hotkeys.register(settings.muteHotkey, action: { [unowned self] in self.driver.toggleMute() }) {
            problems.append(problem)
        }
        if !problems.isEmpty { hotkeyProblem = ([hotkeyProblem].compactMap { $0 } + problems).joined(separator: " ") }
    }

    /// Whether both shortcuts were registered with macOS. For the smoke run.
    var hotkeysRegistered: Bool { environment.registersHotkeys && hotkeyProblem == nil }
}
