// A stand-in agent that plays a fixed script through every phase, so the
// whole interface can be built, seen and rehearsed without AWS, audio or
// the other modules. It makes no sound and touches nothing on the Mac: the
// "targets" it reports are only rectangles for the highlight to show.
//
// Run the app with --scripted to use it. Typing a request makes it answer;
// typing "error" makes it fail, to see how a failure looks.
import CoreGraphics
import Foundation
import SuperSonicTypes

final class ScriptedAgent: AgentRunning, @unchecked Sendable {
    private struct Beat {
        var phase: AgentPhase
        var seconds: Double
        var heard: String?
        var saying: String?
        var doing: String?
        var target: Int?
        var notice: String?
        /// A new turn starts here: what was said and done before is cleared.
        var fresh = false
    }

    private static let script: [Beat] = [
        Beat(phase: .listening, seconds: 1.6),
        Beat(phase: .hearing, seconds: 2.2, fresh: true),
        Beat(phase: .thinking, seconds: 0.8, heard: "What's on my calendar today?", doing: "Reading the screen"),
        Beat(phase: .acting, seconds: 0.9, doing: "Opening Calendar"),
        Beat(phase: .acting, seconds: 1.2, doing: "Clicking Today", target: 0),
        Beat(phase: .speaking, seconds: 3.2, saying: "You have three meetings today. The first is the design review at nine."),
        Beat(phase: .listening, seconds: 2.0),
        Beat(phase: .hearing, seconds: 2.4, fresh: true),
        Beat(phase: .thinking, seconds: 0.7, heard: "Reply to Sam that I'm running five minutes late", doing: "Finding the message"),
        Beat(phase: .acting, seconds: 1.0, doing: "Clicking Reply", target: 1),
        Beat(phase: .acting, seconds: 1.3, doing: "Typing your reply", target: 2),
        Beat(phase: .speaking, seconds: 2.6, saying: "Typed. Say send when you are ready."),
        Beat(phase: .listening, seconds: 1.4),
        Beat(phase: .listening, seconds: 1.8, notice: "The network dropped. Reconnecting."),
    ]

    private let lock = NSLock()
    private var handler: (@MainActor @Sendable (AgentStatus) -> Void)?
    private var status = AgentStatus()
    private var typed: [String] = []
    private var haltAsked = false
    private var task: Task<Void, Never>?
    /// Above 1 plays the script faster (the smoke run uses this).
    private let speed: Double
    /// Rectangles to pretend to act on, in contract coordinates. Asked for on the main actor at each turn.
    private let targets: @MainActor @Sendable () -> [CGRect]

    init(speed: Double = 1, targets: @escaping @MainActor @Sendable () -> [CGRect] = { [] }) {
        self.speed = max(0.1, speed)
        self.targets = targets
    }

    var onStatus: (@MainActor @Sendable (AgentStatus) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    func start() async {
        let already = lock.withLock { task != nil }
        guard !already else { return }
        await update { $0 = AgentStatus(phase: .connecting, muted: $0.muted) }
        let running = Task { [weak self] in
            guard let self else { return }
            guard await self.pause(0.9) else { return }
            await self.run()
        }
        lock.withLock { task = running }
    }

    func stop() async {
        let running = lock.withLock { () -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        running?.cancel()
        await running?.value
        await update { $0 = AgentStatus(phase: .off, muted: $0.muted) }
    }

    func halt() { lock.withLock { haltAsked = true } }

    func setMuted(_ muted: Bool) {
        Task { await update { $0.muted = muted } }
    }

    func send(text: String) async { lock.withLock { typed.append(text) } }

    // MARK: The script

    private func run() async {
        var index = 0
        while !Task.isCancelled {
            if let text = lock.withLock({ typed.isEmpty ? nil : typed.removeFirst() }) {
                guard await answer(typed: text) else { return }
                continue
            }
            let beat = Self.script[index % Self.script.count]
            index += 1
            // A muted microphone hears nothing: wait in "listening" instead of pretending to hear.
            if beat.phase == .hearing, lock.withLock({ status.muted }) {
                index -= 1
                await update { $0.phase = .listening }
                guard await pause(0.3) else { return }
                continue
            }
            switch await play(beat) {
            case .finished: break
            case .cancelled: return
            case .halted:
                await update {
                    $0.phase = .listening
                    $0.doing = ""
                    $0.saying = ""
                    $0.target = nil
                }
                guard await pause(1.5) else { return }
                // Carry on with the next turn rather than the rest of the one that was stopped.
                while !Self.script[index % Self.script.count].fresh { index += 1 }
            case .typed: break
            }
        }
    }

    private enum Outcome { case finished, cancelled, halted, typed }

    private func play(_ beat: Beat) async -> Outcome {
        let rects = await MainActor.run { targets() }
        await update { status in
            status.phase = beat.phase
            if beat.fresh {
                status.heard = ""
                status.saying = ""
                status.doing = ""
            }
            if let heard = beat.heard { status.heard = heard }
            if let saying = beat.saying { status.saying = saying }
            if let doing = beat.doing { status.doing = doing }
            if beat.phase != .acting && beat.phase != .thinking { status.doing = "" }
            status.target = beat.target.flatMap { rects.indices.contains($0) ? rects[$0] : nil }
            status.notice = beat.notice
        }
        let frames = max(1, Int(beat.seconds / speed * 30))
        for frame in 0..<frames {
            guard await pause(1.0 / 30, scaled: false) else { return .cancelled }
            if lock.withLock({ haltAsked }) {
                lock.withLock { haltAsked = false }
                return .halted
            }
            if lock.withLock({ !typed.isEmpty }) { return .typed }
            let level = Self.speechLevel(Double(frame) / 30)
            await update { status in
                status.micLevel = beat.phase == .hearing ? level : (beat.phase == .listening ? level * 0.06 : 0)
                status.speakerLevel = beat.phase == .speaking ? level : 0
            }
        }
        return .finished
    }

    /// Returns false when the session was stopped meanwhile.
    private func answer(typed text: String) async -> Bool {
        if text.trimmingCharacters(in: .whitespaces).lowercased() == "error" {
            await update {
                $0 = AgentStatus(
                    phase: .error, error: "Could not reach Amazon Bedrock. Check your AWS sign-in in Settings, then start again.",
                    muted: $0.muted)
            }
            return false
        }
        let beats = [
            Beat(phase: .thinking, seconds: 0.7, heard: text, doing: "Working it out", fresh: true),
            Beat(phase: .speaking, seconds: 2.6, saying: "You typed: \(text). This is the scripted stand-in, so nothing was done."),
            Beat(phase: .listening, seconds: 1.2),
        ]
        for beat in beats {
            let outcome = await play(beat)
            if outcome == .cancelled { return false }
            if outcome != .finished { break }  // halted, or something new was typed
        }
        return true
    }

    // MARK: Plumbing

    /// Change the status under the lock, then report it on the main actor, in order.
    private func update(_ change: (inout AgentStatus) -> Void) async {
        let (snapshot, handler) = lock.withLock { () -> (AgentStatus, (@MainActor @Sendable (AgentStatus) -> Void)?) in
            change(&status)
            return (status, self.handler)
        }
        await MainActor.run { handler?(snapshot) }
    }

    /// Sleeps; false when cancelled.
    private func pause(_ seconds: Double, scaled: Bool = true) async -> Bool {
        let duration = scaled ? seconds / speed : seconds
        do { try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000)) } catch { return false }
        return !Task.isCancelled
    }

    /// Loudness that rises and falls like syllables and words. The same curve every run.
    static func speechLevel(_ t: Double) -> Float {
        let syllable = abs(sin(t * 9.5))
        let word = 0.35 + 0.65 * abs(sin(t * 2.3 + 0.8))
        let breath = t.truncatingRemainder(dividingBy: 1.9) > 1.6 ? 0.15 : 1.0
        return Float(min(1, 0.05 + 0.9 * syllable * word * breath))
    }
}
