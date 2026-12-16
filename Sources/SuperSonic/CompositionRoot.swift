// THE COMPOSITION ROOT: the only file in the app that names types from the
// other modules. Everything else works against the contracts in
// SuperSonicTypes and the small protocols in System/. If a module changes
// an initialiser, this is the one file to edit.
import AppKit
import ApplicationServices
import MacControl
import SonicAudio
import SonicKit
import SonicVideo
import SuperSonicCore
import SuperSonicTypes

/// Facts the app shows that only the other modules know: which Regions, voices and vision model there are.
/// Not tied to the main actor, so the catalog can read them from anywhere.
enum ModuleFacts {
    static let regions: [String] = NovaSonicSession.regions
    /// Every voice the service takes, with the name a person knows it by.
    static let voices: [Catalog.Voice] = NovaSonicSession.voices.map { Catalog.Voice(id: $0.id, name: $0.name, language: $0.language) }
    static let defaultVoice = NovaSonicSession.defaultVoice
    /// The voice model every session uses.
    static let voiceModel = NovaSonicSession.defaultModel
    /// A base model id: BedrockVision works out the inference profile for the Region itself.
    static let defaultVisionModel = BedrockVision.defaultModel
}

@MainActor
enum CompositionRoot {
    /// The running app. `scripted` (the --scripted flag) swaps the real agent for the scripted stand-in:
    /// no AWS, no microphone, nothing done on the Mac. For rehearsing and for looking at the interface.
    static func live(scripted: Bool) -> AppEnvironment {
        AppEnvironment(
            store: DefaultsStore(),
            permissions: SystemPermissions(),
            signIn: SonicKitSignIn(),
            escape: InputWatcherEscape(watcher: inputWatcher),
            makeAgent: scripted ? scriptedAgent : realAgent,
            standIn: scripted)
    }

    /// For `--smoke --live`: the real parts around the scripted agent, with onboarding kept shut. It reads the
    /// real settings and permissions and changes neither, so the app's real start-up path can be run safely.
    static func liveWithoutOnboarding() -> AppEnvironment {
        var environment = live(scripted: true)
        environment.opensOnboarding = false
        return environment
    }

    /// The smoke run: nothing stored, no permission asked, no AWS, no audio, no event tap.
    static func smoke(stuck: Bool) -> AppEnvironment {
        AppEnvironment(
            store: MemoryStore([AppSettings.Key.finished: true, AppSettings.Key.awsConfirmed: true]),
            permissions: FixedPermissions(),
            signIn: FixedSignIn(),
            escape: KeyMonitorEscapeWatcher(),
            makeAgent: { _, _ in
                let agent = ScriptedAgent(speed: 4, targets: scriptedTargets)
                return stuck ? StuckAgent(agent) : agent
            },
            standIn: true,
            opensOnboarding: false)
    }

    /// For `--smoke --real`: the real agent and every real part, started from a shell. Settings live in memory
    /// and nothing is written to the user's preferences; the AWS profile and Region come from the shell's
    /// AWS_PROFILE and AWS_REGION and travel the same way a choice made in Settings does. Onboarding stays shut.
    /// `noAudio` swaps the microphone and speakers for a stand-in that hears nothing and plays nothing.
    static func realSmoke(noAudio: Bool) -> AppEnvironment {
        let shell = ProcessInfo.processInfo.environment
        var values: [String: Any] = [AppSettings.Key.finished: true, AppSettings.Key.awsConfirmed: true]
        if let profile = shell["AWS_PROFILE"], !profile.isEmpty { values[AppSettings.Key.profile] = profile }
        if let region = shell["AWS_REGION"] ?? shell["AWS_DEFAULT_REGION"], !region.isEmpty { values[AppSettings.Key.region] = region }
        let probe = SessionProbe()
        probe.mac = mac
        self.probe = probe
        self.noAudio = noAudio
        return AppEnvironment(
            store: MemoryStore(values),
            permissions: SystemPermissions(),
            signIn: SonicKitSignIn(),
            escape: InputWatcherEscape(watcher: inputWatcher),
            makeAgent: realAgent,
            standIn: false,
            opensOnboarding: false,
            probe: probe)
    }

    // MARK: The agent

    /// The real session: Nova Sonic for the voice, the Mac's microphone and speakers, MacControl for the hands,
    /// a vision model for the eyes, tied together by SuperSonicCore's AgentSession.
    ///
    /// A new voice session, audio and agent are made for every Start: one NovaSonicSession is one conversation.
    /// `config.visionModel` is nil when the user left the choice on Automatic.
    /// What the agent is told for this session: the shipped instructions, with the user's notes at their end.
    static func agentOptions(_ config: SessionConfig) -> AgentOptions {
        var options = AgentOptions()
        options.notes = config.notes
        return options
    }

    /// Where recordings and cuts are written: a SuperSonic folder in the user's Movies.
    static var videoFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return movies.appendingPathComponent("SuperSonic", isDirectory: true)
    }

    /// The real parts behind record, watch and cut.
    static func videoParts(_ aws: AWSSettings) -> VideoParts {
        VideoParts(
            recorder: ScreenRecorder(), watcher: BedrockVideo(settings: aws), editor: VideoEditor(), files: MacFileFinder(), folder: videoFolder,
            player: QuickTimePlayer())
    }

    static func realAgent(_ config: SessionConfig, reports: SessionReports) -> AgentRunning {
        let voice = NovaSonicSession(settings: config.aws, voice: config.voice, model: NovaSonicSession.defaultModel)
        let sight = BedrockVision(settings: config.aws, model: config.visionModel ?? BedrockVision.defaultModel)
        // Which inference profile this Region offers for the model is asked once and takes most of a second:
        // ask now, so the first look does not pay for it. The answer goes in the session log.
        Task.detached(priority: .utility) {
            let model = await sight.resolvedModel()
            reports.trace?(TraceLine(kind: "info", text: "the vision model is called as \(model) in this Region"))
        }

        let audio: AudioIO
        var speakers: VoiceProcessingAudio?
        if noAudio {
            audio = SilentAudio()
        } else {
            let real = VoiceProcessingAudio()
            // The microphone could not be opened, or not reopened after the sound devices changed. AgentRunning
            // has no way to say so, so it goes to the app directly.
            real.onFailure = reports.fail
            // The sound hardware changing, a speaker that stalled and what was done: one line each in the session log.
            real.onNote = { text in reports.trace?(TraceLine(kind: "info", text: "sound: " + text)) }
            // Known a few seconds in, once the engine is up: without echo cancelling the user cannot talk over it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak real] in
                if real?.isHalfDuplex == true {
                    reports.note("Echo cancelling is off on this sound device: wait for SuperSonic to finish before you speak.")
                }
            }
            audio = real
            speakers = real
        }

        // The real smoke run listens in on what the microphone delivers; the app itself never does.
        let tap = probe.map { _ in TappedAudio(audio) }
        let artist = BedrockArtist(settings: config.aws)
        // Which inference profile the drawing model has in this Region is asked once: ask now, not at the first drawing.
        Task.detached(priority: .utility) { _ = await artist.resolvedModel() }
        let session = AgentSession(
            voice: voice, audio: tap ?? audio, mac: mac, sight: sight, video: videoParts(config.aws),
            drawing: DrawParts(artist: artist, hand: mac), options: agentOptions(config))
        // The user's own hands on the mouse or keyboard: the agent waits until they are still.
        inputWatcher.onUserActivity = { [weak session] _ in session?.userActivity() }

        // What the agent does, as it does it: to the session log when one is kept, and to the real smoke run.
        let sink = probe?.sink
        if reports.trace != nil || sink != nil {
            session.onTrace = { event in
                let line = traceLine(event)
                reports.trace?(line)
                sink?(line)
            }
        }
        // The agent's own account of the session, asked for when the log is closed.
        reports.summary.provide { [session] in summary(of: session) }

        if let probe {
            if let tap { probe.microphone = { tap.facts } }
            probe.isPlaying = { [weak audio] in audio?.isPlaying ?? false }
            probe.isHalfDuplex = { [weak speakers] in speakers?.isHalfDuplex ?? false }
            Task {
                let model = await sight.resolvedModel()
                probe.visionModel = model
            }
        }
        return session
    }

    /// One MacController for the life of the app: it keeps an index of apps that is worth keeping warm, and it
    /// needs the main run loop the app has.
    static let mac = MacController()

    /// One InputWatcher for the life of the app: "Esc twice" for the app (see InputWatcherEscape) and the
    /// user's activity for the agent (see `realAgent`).
    static let inputWatcher = InputWatcher()

    /// Set by `realSmoke`: where the real smoke run looks beneath the contract.
    private static var probe: SessionProbe?
    /// Set by `realSmoke`: no microphone and no speakers.
    private static var noAudio = false

    static func scriptedAgent(_ config: SessionConfig, reports: SessionReports) -> AgentRunning {
        ScriptedAgent(targets: scriptedTargets)
    }

    /// What the agent did, in the app's own terms. Texts are passed on whole; the log decides how much to keep.
    private nonisolated static func traceLine(_ event: AgentTrace) -> TraceLine {
        switch event {
        case .heard(let text): return TraceLine(kind: "heard", text: text)
        case .said(let text): return TraceLine(kind: "said", text: text)
        case .toolCall(let call): return TraceLine(kind: "tool", name: call.name, text: call.arguments.json)
        case .toolResult(let call, let result, let seconds):
            return TraceLine(kind: "result", name: call.name, text: result.json, seconds: seconds)
        case .note(let text): return TraceLine(kind: "note", text: text)
        case .interrupted: return TraceLine(kind: "interrupted", text: "")
        case .halted: return TraceLine(kind: "halted", text: "")
        case .info(let text): return TraceLine(kind: "info", text: text)
        }
    }

    /// The timings the agent keeps for each turn, and the tokens the service counted, in plain words.
    private nonisolated static func summary(of session: AgentSession) -> String {
        func seconds(_ value: Double?) -> String { value.map { String(format: "%.2f s", $0) } ?? "never" }
        var lines = ["Turns: \(session.timings.count)"]
        for (index, turn) in session.timings.enumerated() {
            lines.append("  \(index + 1). \(turn.typed ? "typed" : "spoken"): \(SessionLogFormat.cut(SessionLogFormat.oneLine(turn.heard), to: 120))")
            let from = turn.typed ? "from the typed request" : "from the end of speech"
            var times = "     \(from): first tool call \(seconds(turn.toFirstToolCall)), first sound \(seconds(turn.toFirstAudio)), end of the turn \(seconds(turn.toTurnEnd))"
            if !turn.typed { times += ", transcript \(seconds(turn.toTranscript))" }
            lines.append(times)
            for tool in turn.tools {
                let next = tool.resultToAudio.map { String(format: "then %.2f s from its result to the model's next sound", $0) }
                    ?? tool.resultToNextCall.map { String(format: "then %.2f s from its result to the next tool call", $0) }
                    ?? "and nothing followed its result"
                lines.append(String(format: "     tool %@ ran %.2f s, %@", tool.name, tool.ran, next))
            }
        }
        let usage = session.usage
        lines.append("Tokens counted by the service: \(usage.input) in, \(usage.output) out")
        return lines.joined(separator: "\n")
    }

    /// Rectangles for the stand-in agent to "act on": three button-sized spots on the screen the pointer is on,
    /// in contract coordinates, so the highlight can be seen working on whichever display is in use.
    static let scriptedTargets: @MainActor @Sendable () -> [CGRect] = {
        guard let screen = Screens.underPointer() else { return [] }
        let area = Screens.layout.topLeft(fromAppKit: screen.visibleFrame)
        func spot(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: area.minX + area.width * x, y: area.minY + area.height * y, width: width, height: height)
        }
        return [spot(0.30, 0.34, 96, 30), spot(0.62, 0.52, 120, 34), spot(0.36, 0.66, 320, 44)]
    }
}

// MARK: - Adapters

/// SonicKit's profile list and sign-in check, behind the app's own protocol.
struct SonicKitSignIn: AWSSignInChecking {
    func profileNames() -> [String] { AWSProfiles.names() }

    func check(_ settings: AWSSettings) async -> SignInReport {
        let found = await AWSCredentials.check(settings)
        return SignInReport(found: found.found, message: found.message)
    }
}

/// MacControl's InputWatcher, behind the app's own protocol. Only "Esc twice" is used here.
@MainActor
final class InputWatcherEscape: EscapeWatching {
    private let watcher: InputWatcher
    var onDoubleEscape: (() -> Void)?
    private var retry: Timer?

    init(watcher: InputWatcher) { self.watcher = watcher }

    var cannotSeeKeys: Bool { InputWatcher.keyboardIsHidden }

    func start() {
        watcher.onEscapeTwice = { [weak self] in
            // InputWatcher calls on its own thread.
            Task { @MainActor in self?.onDoubleEscape?() }
        }
        tryStart()
    }

    func stop() {
        retry?.invalidate()
        retry = nil
        watcher.stop()
    }

    /// The watcher needs Accessibility. It is not started before that is granted, so that macOS is never
    /// made to show a second, confusing prompt ("receive keystrokes") in the middle of onboarding; it is
    /// tried again every two seconds until then.
    private func tryStart() {
        if AXIsProcessTrusted(), watcher.start() {
            retry?.invalidate()
            retry = nil
            return
        }
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tryStart() }
        }
    }
}
