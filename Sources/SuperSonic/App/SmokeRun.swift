// The smoke run: start the real app (menu-bar item, display, highlight,
// shortcuts) against the scripted agent for a few seconds, write down what
// was seen, and quit. It opens no window that can take the keyboard,
// stores nothing, asks for no permission and makes no sound, so it is safe
// to run while the Mac is in use.
//
// The report is one JSON object on standard output. The last thing it does
// is ask to quit and print the time, so the caller can check how long the
// process took to go away.
import AppKit
import SuperSonicTypes

struct SmokeOptions: Equatable {
    var seconds: Double
    /// Use an agent that never finishes stopping.
    var stuck = false
    /// Use the real settings store, permissions, sign-in check and input watcher (reading only), to prove the
    /// app's real start-up path. The agent is still the scripted one, and onboarding still does not open.
    var live = false
    /// Where to save a picture of the live display's own window, part-way through. Nil saves none.
    /// For a real run: the start of the names of the pictures taken in each state.
    var picture: String?

    // A real session (see RealRun).
    var real = false
    /// Requests to send the way the typing panel does, in order.
    var typed: [String] = []
    /// Seconds into each request at which to stop it, the way Esc twice does.
    var haltAfter: Double?
    /// Stop the first session once it listens, and start a second.
    var restart = false
    /// Start with the microphone muted.
    var muted = false
    /// A text the front window must hold at the end, read through Accessibility.
    var expect: String?
    /// No microphone and no speakers: a stand-in that hears nothing and plays nothing. For when both are in use.
    var noAudio = false

    // Any smoke run.
    /// Stay out of sight: no menu-bar item, and the display and the highlight are never put on screen.
    var hidden = false
    /// Keep a session log in this folder (the user's own log folder is never used by a smoke run).
    var logFolder: String?
}

@MainActor
final class SmokeRun {
    private let controller: AppController
    private let escape: EscapeWatching
    private let seconds: Double
    private let stuck: Bool
    private let picture: String?
    private var phases: [String] = []
    private var titles: [String] = []
    private var sawStoppedNotice = false
    private var tookHighlight = false
    private var hudFrames: [String] = []
    private var timer: Timer?
    private var report: [String: Any] = [:]

    init(controller: AppController, escape: EscapeWatching, options: SmokeOptions) {
        self.controller = controller
        self.escape = escape
        seconds = options.seconds
        stuck = options.stuck
        picture = options.picture
    }

    func begin() {
        report["hotkeysRegistered"] = controller.hotkeysRegistered
        report["hotkeyProblem"] = controller.hotkeyProblem ?? ""
        report["menuAtStart"] = menuTitles()
        report["screens"] = NSScreen.screens.map { Self.text($0.frame) }
        report["pointerScreen"] = Screens.underPointer().map { Self.text($0.frame) } ?? ""
        report["highlightOnEachScreen"] = highlightOnEachScreen()

        controller.toggle()
        // Watch what the display shows while the script plays.
        let watch = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(watch, forMode: .common)
        timer = watch

        // A picture of the live display, drawn from its own window (not from the screen), while the script speaks.
        after(seconds * 0.6) { [weak self] in
            guard let self, let picture = self.picture, let png = self.controller.hud.snapshot() else { return }
            try? png.write(to: URL(fileURLWithPath: picture))
        }
        // Part-way through: Esc twice, as the input watcher would report it.
        after(seconds * 0.72) { [weak self] in self?.escape.onDoubleEscape?() }
        after(seconds * 0.86) { [weak self] in self?.controller.driver.toggleMute() }
        after(seconds) { [weak self] in self?.finish() }
    }

    private func sample() {
        let display = controller.hud.model.display
        if phases.last != display.phase.rawValue { phases.append(display.phase.rawValue) }
        if titles.last != display.title { titles.append(display.title) }
        if display.lines.contains(where: { $0.kind == .notice && $0.text == "Stopped." }) { sawStoppedNotice = true }
        let frame = Self.text(controller.hud.frame)
        if controller.hud.isVisible, hudFrames.last != frame { hudFrames.append(frame) }
        // The first time the script acts on a target: a picture of the live highlight, a moment after it appears.
        if let picture, !tookHighlight, controller.highlight.frame != nil {
            tookHighlight = true
            after(0.15) { [weak self] in
                guard let png = self?.controller.highlight.snapshot() else { return }
                let url = URL(fileURLWithPath: picture)
                let name = url.deletingPathExtension().lastPathComponent + "-highlight.png"
                try? png.write(to: url.deletingLastPathComponent().appendingPathComponent(name))
            }
        }
    }

    private func finish() {
        timer?.invalidate()
        report["phasesSeen"] = phases
        report["titlesSeen"] = titles
        report["sawStoppedNoticeAfterEscTwice"] = sawStoppedNotice
        report["mutedAfterToggle"] = controller.hud.model.display.muted
        report["hudVisible"] = controller.hud.isVisible
        report["hudFrames"] = hudFrames
        report["hudCanTakeKeyboard"] = controller.hud.canTakeKeyboard
        report["hudButtonsMeasured"] = controller.hud.buttonsMeasured
        report["hudCardPiecesMeasured"] = controller.hud.model.cardFrames.count
        // True unless the pointer happens to be resting on the display right now.
        report["hudLetsClicksThrough"] = controller.hud.letsClicksThrough
        report["hudOnPointerScreen"] = Screens.underPointer().map { $0.frame.intersects(controller.hud.frame) } ?? false
        report["highlightLetsClicksThrough"] = controller.highlight.letsClicksThrough
        // The whole point: none of this took the keyboard from whoever is using the Mac.
        report["appIsActive"] = NSApp.isActive
        report["keyWindow"] = NSApp.keyWindow?.title ?? "none"
        report["menuWhileRunning"] = menuTitles()
        report["stuckAgent"] = stuck
        let facts = controller.facts()
        report["permissionsRead"] = [
            "microphone": facts.microphone.rawValue, "accessibility": facts.accessibility, "screenRecording": facts.screenRecording,
        ]
        report["onboardingFinished"] = facts.finished
        report["quitAskedAt"] = Date().timeIntervalSince1970
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        {
            print(text)
            fflush(stdout)
        }
        controller.quit()
    }

    /// Puts the highlight on a target in the middle of every display in turn and notes where its window went.
    private func highlightOnEachScreen() -> [[String: Any]] {
        let layout = Screens.layout
        var results: [[String: Any]] = []
        for (index, screen) in NSScreen.screens.enumerated() {
            let spot = CGRect(x: screen.frame.midX - 60, y: screen.frame.midY - 16, width: 120, height: 32)
            let target = layout.topLeft(fromAppKit: spot)
            controller.highlight.show(target)
            let window = controller.highlight.frame ?? .zero
            results.append([
                "screen": index, "screenFrame": Self.text(screen.frame), "target": Self.text(target),
                "window": Self.text(window),
                // The window must surround the spot it was asked to mark, on that display.
                "surroundsTarget": window.contains(spot), "insideScreen": screen.frame.contains(window),
            ])
        }
        controller.highlight.show(nil)
        return results
    }

    /// The menu's entries as they would be shown: from the real menu when there is one, else from the same model.
    private func menuTitles() -> [String] {
        controller.statusItem?.currentTitles()
            ?? MenuModel.entries(controller.menuState()).map { $0.kind == .separator ? "-" : $0.title }
    }

    private func after(_ delay: Double, _ work: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { work() } }
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func text(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
    }
}
