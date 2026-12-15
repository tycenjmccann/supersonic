// From the agent's status to what the on-screen display shows. Every rule
// about wording, which caption leads and which way the waveform runs lives
// here, as plain data, so it can be tested without drawing anything.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// Whose turn it is, which picks the colour: blue is the user, magenta is SuperSonic.
enum Tone: String, Sendable {
    case you
    case sonic
    /// Handing over from one to the other (connecting, thinking).
    case both
    /// Nothing happening.
    case quiet
    case alert
}

/// What the waveform does. Each is a different motion on purpose.
enum WaveMode: String, Sendable {
    /// A dim, still row: off, muted or failed.
    case flat
    /// Calm ripple while waiting for the user; the microphone still shows through faintly.
    case idle
    /// The user's voice, travelling toward the nose.
    case mic
    /// SuperSonic's voice, streaming away from the nose.
    case speaker
    /// One band sweeping across: connecting.
    case scan
    /// A standing shimmer: thinking.
    case shimmer
    /// Fast pulses: doing something on the Mac.
    case streak
}

struct CaptionLine: Equatable, Sendable {
    enum Kind: String, Sendable {
        case you
        case sonic
        case doing
        case hint
        case notice
        case error
    }

    let kind: Kind
    let text: String
    /// The line the eye should land on. Exactly one per display, when there are lines at all.
    let leads: Bool
}

struct HUDDisplay: Equatable, Sendable {
    let phase: AgentPhase
    /// One or two words, upper case.
    let title: String
    let tone: Tone
    let wave: WaveMode
    /// At most three, the leading one first.
    let lines: [CaptionLine]
    let muted: Bool
    /// True while a session is on, so the display shows Stop instead of Start.
    let running: Bool

    static let maxLines = 3

    init(status: AgentStatus, toggle: Hotkey = .defaultToggle, mute: Hotkey = .defaultMute) {
        let heard = Self.clean(status.heard, keep: .head)
        let saying = Self.clean(status.saying, keep: .tail)
        let doing = Self.clean(status.doing, keep: .head)
        let notice = Self.clean(status.notice ?? "", keep: .head)
        // Commands in a failure come in backticks (for the windows that show them as something to copy); here they are plain words.
        let failure = Self.clean(CommandText.plain(status.error ?? ""), keep: .head, limit: Self.maxErrorCharacters)
        // The contract sets the phase to .error while an error is set; be safe if only one of the two arrives.
        let failed = status.phase == .error || !failure.isEmpty

        var lines: [CaptionLine] = []
        func lead(_ kind: CaptionLine.Kind, _ text: String) { lines.append(CaptionLine(kind: kind, text: text, leads: true)) }
        func also(_ kind: CaptionLine.Kind, _ text: String) {
            if !text.isEmpty { lines.append(CaptionLine(kind: kind, text: text, leads: false)) }
        }

        phase = failed ? .error : status.phase
        muted = status.muted
        running = !failed && status.phase != .off

        if failed {
            title = "PROBLEM"
            tone = .alert
            wave = .flat
            lead(.error, failure.isEmpty ? "Something went wrong and the session stopped." : failure)
            // A long failure (one that says what to run in Terminal) needs the whole sheet; it says what to do itself.
            if failure.count <= Self.roomForHint { also(.hint, "Press \(toggle.display) to try again.") }
        } else {
            switch status.phase {
            case .off, .error:
                title = "OFF"
                tone = .quiet
                wave = .flat
                lead(.hint, "Press \(toggle.display) to start.")
            case .connecting:
                title = "CONNECTING"
                tone = .both
                wave = .scan
                lead(.hint, "Reaching Amazon Nova Sonic.")
            case .listening:
                if doing == Self.stopped {
                    // Esc twice (or "stop") while it was doing something: say so for a moment.
                    title = "STOPPED"
                    tone = .quiet
                    wave = .flat
                    lead(.hint, "Stopped. Say or type what to do next.")
                } else if status.muted {
                    title = "MUTED"
                    tone = .quiet
                    wave = .flat
                    lead(.hint, "The microphone is off. Press \(mute.display) to turn it on.")
                } else {
                    title = "LISTENING"
                    tone = .you
                    wave = .idle
                    // The last thing it said stays readable while it waits; otherwise invite the user to talk.
                    if saying.isEmpty { lead(.hint, "Go ahead, I'm listening.") } else { lead(.sonic, saying) }
                }
            case .hearing:
                title = "HEARING YOU"
                tone = .you
                wave = .mic
                lead(.you, heard.isEmpty ? "…" : heard)
            case .thinking:
                // A tool is running, or the model is working out a reply. The model says nothing while it
                // looks at the screen (one to two seconds), so what it is doing has to lead here.
                let work = Work(doing)
                title = work.title
                tone = work == .waiting ? .you : .both
                wave = work.wave
                switch work {
                case .none:
                    if heard.isEmpty { lead(.hint, "Working it out.") } else { lead(.you, heard) }
                case .waiting:
                    lead(.doing, "Waiting for your hands to be still.")
                    also(.hint, "It carries on when you let go of the mouse and keyboard.")
                case .stopped:
                    lead(.hint, "Stopped. Say or type what to do next.")
                case .looking, .reading, .other:
                    lead(.doing, doing)
                    also(.you, heard)
                }
            case .speaking:
                title = "SPEAKING"
                tone = .sonic
                wave = .speaker
                lead(.sonic, saying.isEmpty ? "…" : saying)
                also(.you, heard)
            case .acting:
                title = "ACTING"
                tone = .sonic
                wave = .streak
                lead(.doing, doing.isEmpty ? "Working on your Mac." : doing)
                also(.you, heard)
            }
        }

        // A notice is short-lived and matters now, so it takes the place of the least important line.
        // One that only repeats a line already shown ("Stopped.") is left out.
        let repeats = lines.contains { Self.sameWords($0.text, notice) || $0.text.hasPrefix(notice) }
        if !notice.isEmpty && !failed && !repeats {
            if lines.count >= Self.maxLines { lines.removeLast() }
            lines.append(CaptionLine(kind: .notice, text: notice, leads: false))
        }
        self.lines = Array(lines.prefix(Self.maxLines))
    }

    /// The highlight follows the status, but only while a session is on: a
    /// stale rectangle must not stay on screen after Stop or a failure.
    static func target(for status: AgentStatus) -> CGRect? {
        guard status.phase != .off, status.phase != .error, status.error == nil else { return nil }
        guard let target = status.target, !target.isNull, !target.isInfinite, target.width > 0, target.height > 0 else { return nil }
        return target
    }

    // MARK: What the agent says it is doing

    /// The word the agent puts in `doing` after Esc twice.
    static let stopped = "Stopped"

    /// What kind of work a `doing` text names, while no action is on screen yet. The agent's wordings are
    /// "Looking at the screen", "Looking for …", "Reading the screen", "Waiting for you" and "Stopped".
    enum Work: Equatable {
        case none
        /// A picture of the screen is with the vision model: the slow one.
        case looking
        case reading
        /// The user's own hands are on the mouse or keyboard; the agent waits.
        case waiting
        case stopped
        case other

        init(_ doing: String) {
            if doing.isEmpty {
                self = .none
            } else if doing == HUDDisplay.stopped {
                self = .stopped
            } else if doing.hasPrefix("Looking") {
                self = .looking
            } else if doing.hasPrefix("Reading") {
                self = .reading
            } else if doing.hasPrefix("Waiting") {
                self = .waiting
            } else {
                self = .other
            }
        }

        var title: String {
            switch self {
            case .none, .other: return "THINKING"
            case .looking: return "LOOKING"
            case .reading: return "READING"
            case .waiting: return "WAITING FOR YOU"
            case .stopped: return "STOPPED"
            }
        }

        /// Looking sweeps like a scan, because it takes a second or two and nothing is said meanwhile.
        var wave: WaveMode {
            switch self {
            case .looking, .reading: return .scan
            case .waiting: return .idle
            case .stopped: return .flat
            case .none, .other: return .shimmer
            }
        }
    }

    /// The same words, whatever the capitals and the full stop.
    static func sameWords(_ a: String, _ b: String) -> Bool {
        func bare(_ text: String) -> String { text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        return !bare(a).isEmpty && bare(a) == bare(b)
    }

    // MARK: Text

    enum Keep { case head, tail }

    static let maxCharacters = 180
    /// A failure may be longer: it has to be able to say what to do about it.
    static let maxErrorCharacters = 270
    /// Up to this length a failure leaves room for the line that says how to try again.
    static let roomForHint = 150

    /// One tidy line: no line breaks or runs of spaces, and never longer than
    /// the display can show. Speech keeps its newest words (the tail); the
    /// rest keep their start.
    static func clean(_ text: String, keep: Keep, limit: Int = maxCharacters) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let joined = words.joined(separator: " ")
        guard joined.count > limit else { return joined }
        switch keep {
        case .head:
            return String(joined.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
        case .tail:
            let tail = String(joined.suffix(limit - 1))
            // Start on a whole word.
            let start = tail.firstIndex(of: " ").map { tail.index(after: $0) } ?? tail.startIndex
            return "…" + tail[start...]
        }
    }
}
