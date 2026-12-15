// The real smoke run: `SuperSonic --smoke --real ...`. A REAL session with
// the real modules (Nova Sonic on Amazon Bedrock, the microphone, the Mac),
// driven through the same paths the interface uses: Start is the hotkey's
// path, a request is the typing panel's path, the stop is Esc twice's path.
// It opens no window that takes the keyboard and stores nothing.
//
// It makes sound unless the Mac's output is muted first; scripts/quiet-run.sh
// does that and puts the sound back afterwards.
//
// Every change of status and everything the agent did is printed with its
// time, then a list of checks, then the app quits.
import AppKit
import ImageIO
import SuperSonicTypes

@MainActor
final class RealRun {
    private let controller: AppController
    private let environment: AppEnvironment
    private let options: SmokeOptions
    private let began = Date()

    private var lastLogged = AgentStatus()
    private var phases: [String] = []
    private var trace: [TraceLine] = []
    private var errors: [String] = []
    private var micLevels: [Float] = []
    private var speakerLevels: [Float] = []
    private var playedSound = false
    private var sampler: Timer?
    private var pictures: Set<String> = []
    private var appsBefore: Set<String> = []
    private var opened: [String] = []
    private var checks: [(ok: Bool, what: String)] = []

    init(controller: AppController, environment: AppEnvironment, options: SmokeOptions) {
        self.controller = controller
        self.environment = environment
        self.options = options
    }

    func begin() {
        controller.onStatus = { [weak self] in self?.status($0) }
        environment.probe?.onTrace = { [weak self] in self?.traced($0) }
        // Levels and "is sound still playing", 25 times a second.
        let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        sampler = timer
        appsBefore = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        Task { await self.script() }
    }

    // MARK: The script

    private func script() async {
        let settings = controller.settings
        let facts = controller.facts()
        say("settings: Region \(settings.awsRegion); AWS profile \(settings.awsProfile == nil ? "the default chain" : "taken from AWS_PROFILE"); "
            + "voice \(settings.session.voice); vision model \(settings.session.visionModel ?? "automatic")")
        say("this process may use: microphone \(facts.microphone.rawValue), Accessibility \(facts.accessibility), Screen Recording \(facts.screenRecording)")
        let signIn = await environment.signIn.check(settings.aws)
        say("AWS sign-in found: \(signIn.found)")
        guard signIn.found else {
            // No sign-in (the shell's AWS_PROFILE names none). Start anyway: this is the chance to see how a
            // session that cannot start is shown, and that Start works again at once afterwards.
            say("no sign-in: starting anyway, to see how the failure is shown")
            _ = controller.start()
            let failed = await reachFailure(within: 40)
            let shown = controller.hud.model.display
            check(failed, "a session that cannot start ends in a failure, not a hang")
            check(shown.title == "PROBLEM" && !(shown.lines.first?.text.isEmpty ?? true), "the display says PROBLEM and why")
            say("the display says: \(shown.lines.map(\.text).joined(separator: " / "))")
            check(!controller.driver.isRunning, "and the session is not left running")
            await pause(0.6)
            if let prefix = options.picture, let png = controller.hud.snapshot() { try? png.write(to: URL(fileURLWithPath: "\(prefix)-problem.png")) }
            say("start again, at once")
            controller.toggle()
            check(controller.driver.status.phase == .connecting, "Start works again at once after a failure (it is connecting)")
            _ = await reachFailure(within: 40)
            errors.removeAll()  // the failures were the point of this run
            return await finish(expectingSound: false)
        }
        if options.noAudio { say("no audio: this run uses no microphone and no speakers") }

        if options.muted {
            controller.driver.setMuted(true)
            say("the microphone is muted before starting")
        }
        say("start")
        guard controller.start() else {
            check(false, "the session started (the microphone is not allowed for this process)")
            return await finish()
        }
        let connected = await reach(.listening, within: 40)
        check(connected, "connected and reached Listening" + (connected ? String(format: " (%.2f s after Start)", clock()) : ""))
        guard connected else { return await finish() }

        if options.restart {
            await pause(1.0)
            say("stop (the first session)")
            controller.toggle()
            check(controller.driver.status.phase == .off, "Stop shows off at once")
            await pause(1.5)
            say("start (a second session)")
            let again = Date()
            controller.toggle()
            let second = await reach(.listening, within: 40)
            check(second, "a second session reached Listening" + (second ? String(format: " (%.2f s after its Start)", Date().timeIntervalSince(again)) : ""))
            guard second else { return await finish() }
        }

        if options.typed.isEmpty {
            await pause(options.seconds)
        } else {
            for text in options.typed {
                await pause(0.6)
                let phasesBefore = phases.count
                say("typed: \(text)")
                controller.send(text)
                if let haltAfter = options.haltAfter {
                    await pause(haltAfter)
                    let before = controller.driver.status
                    say("halt, the way Esc twice does (it was \(before.phase.rawValue)\(before.doing.isEmpty ? "" : ": " + before.doing), sound playing: \(isPlaying))")
                    environment.escape.onDoubleEscape?()
                    await pause(0.5)
                    let after = controller.driver.status
                    say("half a second later: \(after.phase.rawValue), doing \"\(after.doing)\", saying \"\(after.saying)\", notice \"\(after.notice ?? "")\", sound playing: \(isPlaying)")
                    check(!isPlaying, "after the halt no sound is playing")
                    check(after.saying.isEmpty, "after the halt nothing is being said")
                    check(after.phase != .error && after.phase != .off, "after the halt the session is still on")
                    check(after.target == nil, "after the halt nothing is highlighted as a target")
                }
                let ended = await turnEnds(within: 75, begun: options.haltAfter != nil)
                check(ended, "the request came back to Listening with no sound left playing")
                let seen = Array(phases[phasesBefore...])
                say("phases for this request: \(seen.joined(separator: " > "))")
                if options.haltAfter == nil {
                    check(seen.contains("thinking"), "the request went through thinking")
                    check(seen.contains("speaking"), "the request was answered out loud (speaking)")
                    check(seen.last == "listening", "and it ended in listening")
                }
            }
        }

        if let expect = options.expect { await lookForText(expect) }
        await finish()
    }

    /// Everything the run has to say at the end, then quit.
    private func finish(expectingSound: Bool = true) async {
        sampler?.invalidate()
        let tools = trace.filter { $0.kind == "tool" }.map(\.name)
        say("tool calls: \(tools.isEmpty ? "none" : tools.joined(separator: ", "))")
        say("spoken sentences: \(trace.filter { $0.kind == "said" }.count); requests heard (typed or spoken): \(trace.filter { $0.kind == "heard" }.count)")
        if let probe = environment.probe {
            say("vision model called in this Region: \(probe.visionModel.isEmpty ? "not worked out yet" : probe.visionModel); half duplex: \(probe.isHalfDuplex())")
        }

        let distinct = Set(micLevels.map { ($0 * 1000).rounded() }).count
        say(String(format: "microphone level: %d samples, lowest %.3f, highest %.3f, %d different values", micLevels.count, micLevels.min() ?? 0, micLevels.max() ?? 0, distinct))
        say(String(format: "speaker level: highest %.3f; sound was playing at some point: %@", speakerLevels.max() ?? 0, playedSound ? "yes" : "no"))
        if expectingSound, !options.noAudio, let facts = environment.probe?.microphone() {
            let seconds = Double(facts.samples) / 24000
            say(String(format: "microphone audio itself: %d chunks, %.1f s of sound, quietest chunk %.1f dBFS, loudest %.1f dBFS, %d chunks of pure digital silence",
                       facts.chunks, seconds, facts.quietest, facts.loudest, facts.silent))
            // The display's level is zero under -50 dBFS, so in a silent room it does not move. What proves the
            // microphone is live is that sound keeps arriving and is not digital silence.
            check(facts.chunks > 0 && seconds > 1, "the microphone delivered sound for the length of the session")
            check(facts.silent < facts.chunks, "and what it delivered was a real signal, not digital silence")
            check(facts.loudest - facts.quietest > 0.5, "whose loudness varied from moment to moment")
        }
        if options.muted { check((micLevels.max() ?? 0) == 0, "muted: the display's microphone level stayed at zero") }
        if expectingSound {
            check(errors.isEmpty, errors.isEmpty ? "no error was shown" : "no error was shown (got: \(errors.joined(separator: " | ")))")
        }
        if options.typed.isEmpty { check(tools.isEmpty, "nothing said, so no tool was called") }
        check(!isPlaying, "no sound is playing at the end")

        quitWhatThisRunOpened()
        print("")
        for item in checks { print((item.ok ? "CHECK ok      " : "CHECK FAILED  ") + item.what) }
        print("RESULT \(checks.allSatisfy(\.ok) ? "all checks passed" : "\(checks.filter { !$0.ok }.count) check(s) failed")")
        say("quit asked")
        print("QUIT-ASKED \(Date().timeIntervalSince1970)")
        fflush(stdout)
        controller.quit()
    }

    // MARK: Watching

    private func status(_ status: AgentStatus) {
        let display = controller.display(for: status)
        if phases.last != status.phase.rawValue { phases.append(status.phase.rawValue) }
        if let error = status.error, errors.last != error { errors.append(error) }
        if status.doing.hasPrefix("Opening "), !opened.contains(status.doing) { opened.append(status.doing) }

        var parts: [String] = []
        if status.phase != lastLogged.phase { parts.append("phase \(status.phase.rawValue) (shown as \(display.title))") }
        if status.doing != lastLogged.doing { parts.append("doing \"\(status.doing)\"") }
        if status.target != lastLogged.target {
            parts.append(status.target.map { String(format: "target %.0f,%.0f %.0fx%.0f", $0.minX, $0.minY, $0.width, $0.height) } ?? "target cleared")
        }
        if status.heard != lastLogged.heard { parts.append("heard \"\(status.heard)\"") }
        if status.saying != lastLogged.saying { parts.append("saying \"\(status.saying)\"") }
        if status.notice != lastLogged.notice { parts.append("notice \"\(status.notice ?? "")\"") }
        if status.error != lastLogged.error { parts.append("ERROR \"\(status.error ?? "")\"") }
        if status.muted != lastLogged.muted { parts.append(status.muted ? "muted" : "not muted") }
        lastLogged = status
        if !parts.isEmpty { say("· " + parts.joined(separator: "; ")) }

        takePictures(of: display, status: status)
    }

    private func traced(_ line: TraceLine) {
        trace.append(line)
        let entry = SessionLogFormat.entry(for: line)
        let text = entry.text.count > 320 ? String(entry.text.prefix(320)) + "…" : entry.text
        print(String(format: "[%7.3f]   %@: %@", line.at.timeIntervalSince(began), line.kind, text))
        fflush(stdout)
    }

    private func sample() {
        let levels = controller.hud.model.levels
        if controller.driver.isRunning, controller.driver.status.phase != .connecting {
            micLevels.append(levels.mic.latest)
            speakerLevels.append(levels.speaker.latest)
        }
        if isPlaying { playedSound = true }
    }

    private var isPlaying: Bool { environment.probe?.isPlaying() ?? false }

    // MARK: Pictures

    /// Pictures of the live display, drawn from its own window (not from the screen), once per state shown.
    private func takePictures(of display: HUDDisplay, status: AgentStatus) {
        guard let prefix = options.picture else { return }
        let key = display.title.lowercased().replacingOccurrences(of: " ", with: "-")
        if !pictures.contains(key) {
            pictures.insert(key)
            // A moment in, so the captions and the levels of that state are there.
            let delay = display.phase == .acting ? 0.08 : 0.45
            Task {
                await pause(delay)
                guard controller.hud.model.display.title == display.title, let png = controller.hud.snapshot() else {
                    pictures.remove(key)  // the state was gone too soon: try again next time it comes
                    return
                }
                try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(key).png"))
            }
        }
        if display.phase == .speaking, !pictures.contains("speaking-later") {
            pictures.insert("speaking-later")
            Task {
                await pause(1.8)
                guard controller.hud.model.display.phase == .speaking, let png = controller.hud.snapshot() else {
                    pictures.remove("speaking-later")
                    return
                }
                try? png.write(to: URL(fileURLWithPath: "\(prefix)-speaking-later.png"))
            }
        }
        if let target = status.target, !pictures.contains("highlight") {
            pictures.insert("highlight")
            Task { await pictureOfHighlight(target: target, prefix: prefix) }
        }
    }

    /// The highlight, two ways: its own window as drawn, and its real place marked on a picture of the window it
    /// points into (taken without our own windows), to prove it lands on the thing on this Mac's displays.
    private func pictureOfHighlight(target: CGRect, prefix: String) async {
        await pause(0.06)
        if let png = controller.highlight.snapshot() { try? png.write(to: URL(fileURLWithPath: "\(prefix)-highlight.png")) }
        guard let outline = controller.highlight.outlineOnScreen, let mac = environment.probe?.mac else { return }
        let outlineTopLeft = Screens.layout.topLeft(fromAppKit: outline)
        say(String(format: "highlight: target %.0f,%.0f %.0fx%.0f; its outline is at %.0f,%.0f %.0fx%.0f (same coordinates), on display %d of %d",
                   target.minX, target.minY, target.width, target.height, outlineTopLeft.minX, outlineTopLeft.minY, outlineTopLeft.width,
                   outlineTopLeft.height, (Screens.layout.display(showing: outline) ?? -1) + 1, NSScreen.screens.count))
        guard let shot = try? await mac.screenshot(windowOnly: true), let source = CGImageSourceCreateWithData(shot.jpeg as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        let scaleX = CGFloat(image.width) / shot.frame.width
        let scaleY = CGFloat(image.height) / shot.frame.height
        func pixels(_ rect: CGRect) -> CGRect {
            // The picture's rows run downward from the top of `shot.frame`; the drawing context counts upward.
            CGRect(x: (rect.minX - shot.frame.minX) * scaleX, y: CGFloat(image.height) - (rect.maxY - shot.frame.minY) * scaleY,
                   width: rect.width * scaleX, height: rect.height * scaleY)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setStrokeColor(NSColor(hex: 0xFF4FA0).cgColor)
        context.setLineWidth(2.5 * scaleX)
        context.stroke(pixels(outlineTopLeft))
        guard let marked = context.makeImage(),
            let png = NSBitmapImageRep(cgImage: marked).representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: URL(fileURLWithPath: "\(prefix)-highlight-on-window.png"))
    }

    // MARK: After an action

    /// Reads the front window through Accessibility and says whether it holds the text.
    private func lookForText(_ expect: String) async {
        guard let mac = environment.probe?.mac else { return }
        await pause(0.6)
        let front = await mac.snapshot()
        let wanted = expect.lowercased()
        let holders = front.elements.filter { $0.value.lowercased().contains(wanted) || $0.label.lowercased().contains(wanted) }
        say("front window, read through Accessibility: app \(front.app), \(front.elements.count) things in it")
        for holder in holders.prefix(3) {
            say("  found in a \(holder.role): label \"\(holder.label.prefix(60))\" value \"\(holder.value.prefix(80))\"")
        }
        check(!holders.isEmpty, "the front window (\(front.app)) holds \"\(expect)\", read through Accessibility")
    }

    /// Quits the apps the agent opened during this run that were not running before it. They hold no documents.
    private func quitWhatThisRunOpened() {
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, !appsBefore.contains(id), app.activationPolicy == .regular,
                let name = app.localizedName, opened.contains(where: { $0.localizedCaseInsensitiveContains(name) })
            else { continue }
            let asked = app.terminate()
            say("quit \(name), which this run opened and which was not running before: \(asked ? "asked" : "could not ask")")
        }
    }

    // MARK: Small things

    private func reach(_ phase: AgentPhase, within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let now = controller.driver.status.phase
            if now == phase { return true }
            if now == .error || now == .off { return false }
            await pause(0.05)
        }
        return false
    }

    private func reachFailure(within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if controller.driver.status.phase == .error { return true }
            await pause(0.05)
        }
        return false
    }

    /// A request is over when the agent has been listening for a moment and its voice has played out.
    private func turnEnds(within seconds: Double, begun: Bool = false) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        // First it has to begin (unless it already has, and was stopped).
        let beginBy = Date().addingTimeInterval(begun ? 0 : 8)
        while controller.driver.status.phase == .listening, Date() < min(beginBy, deadline) { await pause(0.03) }
        var quietSince: Date?
        while Date() < deadline {
            let phase = controller.driver.status.phase
            if phase == .error || phase == .off { return false }
            if phase == .listening, !isPlaying {
                quietSince = quietSince ?? Date()
                if Date().timeIntervalSince(quietSince!) > 1.5 { return true }
            } else {
                quietSince = nil
            }
            await pause(0.03)
        }
        return false
    }

    private func check(_ ok: Bool, _ what: String) {
        checks.append((ok, what))
        if !ok { say("! FAILED: \(what)") }
    }

    private func clock() -> Double { Date().timeIntervalSince(began) }

    private func say(_ text: String) {
        print(String(format: "[%7.3f] %@", clock(), text))
        fflush(stdout)
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}
