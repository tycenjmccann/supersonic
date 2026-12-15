// Every picture the app can draw of itself: the display in each phase,
// the highlight, each onboarding step, the menu, Settings, the typing
// panel and the icon. All of them use made-up data (profile names,
// sentences), never anything read from this Mac.
import SwiftUI
import SuperSonicTypes

@MainActor
struct Shot {
    let name: String
    let about: String
    /// The same in light and dark (the icon).
    var fixedAppearance = false
    /// One point is one pixel, whatever --scale says (the icon sizes).
    var pixelExact = false
    /// Left out of `--shot all`: the icon sizes are for the bundling script, not for looking at.
    var inAll = true
    let view: @MainActor () -> AnyView
}

@MainActor
enum ShotCatalog {
    static func all() -> [Shot] {
        var shots: [Shot] = []
        for sample in hudSamples {
            shots.append(Shot(name: "hud-\(sample.name)", about: "The display: \(sample.about)") { AnyView(ShotStage { hud(sample) }) })
        }
        shots.append(
            Shot(name: "hud-bottom", about: "The display at the bottom of a screen: captions stand above the pill") {
                AnyView(ShotStage { hud(hudSamples.first { $0.name == "speaking" } ?? hudSamples[0], captionsBelow: false) })
            })
        shots.append(
            Shot(name: "hud-sheet", about: "Every phase of the display on one sheet") {
                AnyView(
                    ShotStage(padding: 6) {
                        VStack(spacing: -34) {
                            ForEach(0..<(hudSamples.count + 1) / 2, id: \.self) { row in
                                HStack(spacing: -22) {
                                    ForEach(hudSamples[(row * 2)..<min(hudSamples.count, row * 2 + 2)], id: \.name) { hud($0) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    })
            })
        shots.append(Shot(name: "highlight", about: "The highlight on a button, at three moments") { AnyView(ShotStage { highlight }) })

        shots += [
            onboardingShot("onboarding-microphone", "Onboarding: microphone, not asked yet", mic: .notAsked, ax: false, screen: false),
            onboardingShot(
                "onboarding-microphone-denied", "Onboarding: microphone was refused", mic: .denied, ax: false, screen: false),
            onboardingShot("onboarding-accessibility", "Onboarding: Accessibility", ax: false, screen: false),
            onboardingShot(
                "onboarding-accessibility-waiting", "Onboarding: Accessibility, waiting for the switch", ax: false, screen: false,
                pressAllow: true),
            onboardingShot("onboarding-screen", "Onboarding: Screen Recording", screen: false),
            onboardingShot(
                "onboarding-screen-waiting", "Onboarding: Screen Recording, asked, waiting for the relaunch", screen: false,
                pressAllow: true),
            onboardingShot("onboarding-aws", "Onboarding: AWS sign-in found"),
            onboardingShot("onboarding-aws-missing", "Onboarding: no AWS sign-in found", signInFound: false, profile: "sandbox"),
            onboardingShot("onboarding-hello", "Onboarding: say hello", awsConfirmed: true),
            onboardingShot(
                "onboarding-hello-listening", "Onboarding: say hello, session on", awsConfirmed: true,
                hello: [AgentStatus(phase: .listening)]),
            onboardingShot(
                "onboarding-hello-heard", "Onboarding: say hello, heard", awsConfirmed: true,
                hello: [AgentStatus(phase: .speaking, heard: "hello", saying: "Hello! I'm ready when you are.")]),
            onboardingShot(
                "onboarding-hello-failed", "Onboarding: say hello, the session failed", awsConfirmed: true,
                hello: [AgentStatus(phase: .error, error: "AWS did not accept the sign-in. Run aws sso login, then try again.")]),
            onboardingShot("onboarding-done", "Onboarding: finished", awsConfirmed: true, finished: true),
            onboardingShot(
                "onboarding-done-skipped", "Onboarding: finished with a step left for later", screen: false, awsConfirmed: true,
                finished: true, skip: true),
        ]

        shots += [
            menuShot("menu-off", "The menu while off", AgentStatus(phase: .off)),
            menuShot(
                "menu-running", "The menu during a session, muted", AgentStatus(phase: .listening, muted: true)),
            menuShot("menu-setup", "The menu before onboarding is finished", AgentStatus(phase: .off), finished: false),
            menuShot(
                "menu-permissions", "The menu when a permission has gone missing", AgentStatus(phase: .off),
                missing: [.accessibility, .screenRecording]),
        ]
        shots.append(
            Shot(name: "menu-logs", about: "The menu when session logs are kept") {
                let display = HUDDisplay(status: AgentStatus(phase: .listening))
                let state = MenuState(display: display, showsLogs: true)
                return AnyView(ShotStage { MenuPreview(entries: MenuModel.entries(state), glyph: StatusItemController.glyph(for: display)) })
            })
        shots.append(Shot(name: "settings", about: "Settings") { AnyView(settings(custom: false)) })
        shots.append(
            Shot(name: "settings-custom", about: "Settings after the display was dragged; no sign-in") { AnyView(settings(custom: true)) })
        shots.append(
            Shot(name: "type", about: "The panel for typing a request") {
                AnyView(ShotStage { TypeView(text: "open my downloads folder") })
            })
        shots.append(Shot(name: "menubar", about: "The menu-bar glyph in each state, enlarged") { AnyView(menuBarGlyphs) })
        shots.append(
            Shot(name: "icon", about: "The app icon at 512 points", fixedAppearance: true) {
                AnyView(AppIconView().frame(width: 512, height: 512))
            })
        for size in iconSizes {
            shots.append(
                Shot(
                    name: "icon-\(size)", about: "The app icon, exactly \(size) pixels", fixedAppearance: true, pixelExact: true,
                    inAll: false
                ) {
                    AnyView(AppIconView().frame(width: CGFloat(size), height: CGFloat(size)))
                })
        }
        return shots
    }

    /// The pixel sizes an .icns file is made of.
    static let iconSizes = [16, 32, 64, 128, 256, 512, 1024]

    // MARK: The display

    struct HUDSample {
        let name: String
        let about: String
        let status: AgentStatus
    }

    static let hudSamples: [HUDSample] = [
        HUDSample(name: "off", about: "off", status: AgentStatus(phase: .off)),
        HUDSample(name: "connecting", about: "connecting", status: AgentStatus(phase: .connecting)),
        HUDSample(name: "listening", about: "listening, nothing said yet", status: AgentStatus(phase: .listening)),
        HUDSample(
            name: "hearing", about: "hearing the user",
            status: AgentStatus(phase: .hearing, heard: "", micLevel: 0.7)),
        HUDSample(name: "thinking", about: "thinking", status: AgentStatus(phase: .thinking, heard: "What's on my calendar today?")),
        HUDSample(
            name: "looking", about: "looking at a picture of the screen (the model is silent meanwhile)",
            status: AgentStatus(phase: .thinking, heard: "Which of these photos has a dog in it?", doing: "Looking at the screen")),
        HUDSample(
            name: "waiting", about: "waiting for the user's hands to be still",
            status: AgentStatus(phase: .thinking, heard: "Click Send", doing: "Waiting for you")),
        HUDSample(name: "stopped", about: "after Esc twice", status: AgentStatus(phase: .listening, doing: "Stopped", notice: "Stopped.")),
        HUDSample(
            name: "speaking", about: "speaking",
            status: AgentStatus(
                phase: .speaking, heard: "What's on my calendar today?",
                saying: "You have three meetings today. The first is the design review at nine.", speakerLevel: 0.8)),
        HUDSample(
            name: "acting", about: "acting on the Mac",
            status: AgentStatus(
                phase: .acting, heard: "Reply to Sam that I'm running five minutes late", doing: "Clicking Reply",
                target: CGRect(x: 400, y: 300, width: 96, height: 30))),
        HUDSample(
            name: "error", about: "a failure in plain words",
            status: AgentStatus(
                phase: .error, error: "Could not reach Amazon Bedrock. Check your AWS sign-in in Settings, then start again.")),
        HUDSample(
            name: "speaking-long", about: "the longest piece of speech shown at once",
            status: AgentStatus(
                phase: .speaking, heard: "What is on my screen?",
                saying: "It contains a long list of files and folders, including things like a read me, a package file and a licence,",
                speakerLevel: 0.8)),
        HUDSample(
            name: "error-long", about: "a failure that says what to run",
            status: AgentStatus(phase: .error, error: FixedSignIn(found: false).report(AWSSettings(profile: "sandbox")).message)),
        HUDSample(name: "muted", about: "muted while listening", status: AgentStatus(phase: .listening, muted: true)),
        HUDSample(
            name: "notice", about: "a notice while listening",
            status: AgentStatus(
                phase: .listening, saying: "Typed. Say send when you are ready.", notice: "The network dropped. Reconnecting.")),
    ]

    static func hud(_ sample: HUDSample, captionsBelow: Bool = true) -> some View {
        // While it only listens the room is quiet, so the picture of "listening" has a quiet microphone too.
        let quiet = sample.status.phase == .listening
        return HUDCard(
            display: HUDDisplay(status: sample.status), levels: LevelHistory.sample(gain: quiet ? 0.05 : 1), clock: .fixed(1.37),
            captionsBelow: captionsBelow)
    }

    // MARK: The highlight

    static var highlight: some View {
        HStack(spacing: 0) {
            ForEach([0.10, 0.34, 2.0], id: \.self) { age in
                ZStack {
                    Text("Send")
                        .font(Theme.Typeface.text(13, .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: 84, height: 28)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor))
                    HighlightRings(outline: CGRect(x: 44, y: 44, width: 92, height: 36), age: age)
                }
                .frame(width: 180, height: 124)
            }
        }
    }

    // MARK: Onboarding

    static func onboardingShot(
        _ name: String, _ about: String, mic: PermissionState = .granted, ax: Bool = true, screen: Bool = true,
        awsConfirmed: Bool = false, finished: Bool = false, pressAllow: Bool = false, signInFound: Bool = true,
        profile: String? = nil, hello: [AgentStatus] = [], skip: Bool = false
    ) -> Shot {
        Shot(name: name, about: about) {
            let settings = AppSettings(
                store: MemoryStore([AppSettings.Key.awsConfirmed: awsConfirmed, AppSettings.Key.finished: finished]))
            settings.awsProfile = profile
            let permissions = FixedPermissions(microphone: mic, accessibility: ax, screenRecording: screen)
            let checker = FixedSignIn(found: signInFound)
            let model = OnboardingModel(settings: settings, permissions: permissions, checker: checker)
            model.settingsDelay = 0
            if skip { model.skip() }
            if pressAllow { model.allow() }
            model.aws.show(profiles: checker.names, report: checker.report(settings.aws))
            if !hello.isEmpty {
                model.sayHello()
                hello.forEach(model.agentChanged)
            }
            return AnyView(OnboardingView(model: model))
        }
    }

    // MARK: Menu, Settings, glyphs

    static func menuShot(
        _ name: String, _ about: String, _ status: AgentStatus, finished: Bool = true, missing: [OnboardingStep] = []
    ) -> Shot {
        Shot(name: name, about: about) {
            let display = HUDDisplay(status: status)
            let state = MenuState(display: display, onboardingFinished: finished, missingPermissions: missing)
            return AnyView(
                ShotStage { MenuPreview(entries: MenuModel.entries(state), glyph: StatusItemController.glyph(for: display)) })
        }
    }

    static func settings(custom: Bool) -> some View {
        let settings = AppSettings(store: MemoryStore())
        let checker = FixedSignIn(found: !custom)
        let aws = AWSChoiceModel(settings: settings, checker: checker)
        if custom {
            settings.keepsSessionLog = true
            settings.placement = HUDPlacement(anchor: .custom, unit: CGPoint(x: 0.72, y: 0.3))
            settings.awsProfile = "demo"
            settings.awsRegion = "eu-north-1"
        }
        aws.show(profiles: checker.names, report: checker.report(settings.aws))
        return SettingsView(settings: settings, aws: aws)
    }

    static var menuBarGlyphs: some View {
        HStack(spacing: 22) {
            ForEach(Array([MenuBarGlyph.Variant.off, .on, .muted, .problem].enumerated()), id: \.offset) { _, variant in
                VStack(spacing: 8) {
                    Image(nsImage: MenuBarGlyph.image(variant))
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 80, height: 72)
                    // And at its real size, which is what matters.
                    Image(nsImage: MenuBarGlyph.image(variant)).renderingMode(.template)
                    Text(String(describing: variant)).font(Theme.Typeface.meta(10))
                }
                .foregroundStyle(Theme.Palette.ink)
            }
        }
        .padding(24)
        .background(Theme.Palette.ground)
    }
}

/// Something like a desktop behind a floating piece, so its shadow and edges can be judged on light and dark ground.
struct ShotStage<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                ZStack(alignment: .trailing) {
                    LinearGradient(
                        colors: [Theme.dynamic(0xC9D4EA, 0x232A45), Theme.dynamic(0xE9EDF6, 0x12172B)], startPoint: .topLeading,
                        endPoint: .bottomTrailing)
                    // Half a window, so part of the piece sits over an app and part over the desktop.
                    Rectangle().fill(Theme.dynamic(0xFFFFFF, 0x1E1F24)).frame(maxWidth: .infinity).padding(.leading, 190)
                        .opacity(0.9)
                })
    }
}
