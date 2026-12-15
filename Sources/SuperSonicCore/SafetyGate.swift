// The state behind the safety rules: who said yes to what, whether the user
// pressed stop, and whether the user is using the Mac. One lock, no model.
//
// The spoken-yes rule: a risky action is refused the first time and its
// question recorded. It runs only on a repeat call made after the user has
// spoken again and said yes. The voice model cannot satisfy that by calling
// twice, by an app note, or by its own voice echoing into the microphone.
import Foundation

public final class SafetyGate: @unchecked Sendable {
    public enum Verdict: Sendable, Equatable {
        /// The user said yes to exactly this since it was asked.
        case go
        /// Ask the user. The first call, or the user has not answered yet.
        case ask
        /// The user answered no.
        case refused
    }

    private struct Asked {
        var atUtterance: Int
        var at: Double
    }

    private let lock = NSLock()
    /// The clock every wait in the agent runs on. The dispatcher takes its clock from here,
    /// so "how long since the user touched the Mac" and "how long have I waited" agree.
    public let clock: AgentClock
    /// How long a question stays open for its answer.
    private let window: TimeInterval
    private var utterances = 0
    private var lastAnswer: (index: Int, text: String)?
    /// One yes allows one action: the utterance that was used up.
    private var spentUtterance = -1
    private var asked: [String: Asked] = [:]
    private var halted = false
    private var haltedAt = -Double.infinity
    private var speechStartedSinceHalt = false
    private var lastActivity = -Double.infinity
    private var lastSpokeAt = -Double.infinity
    private var restated: (from: Int, to: Int)?

    public init(window: TimeInterval = 120, clock: AgentClock = .system) {
        self.window = window
        self.clock = clock
    }

    private func now() -> Double { clock.now() }

    // MARK: - The user's voice

    /// The service heard the user start to talk.
    public func userStartedSpeaking() {
        lock.withLock { if halted { speechStartedSinceHalt = true } }
    }

    /// What the user said, or typed. `agentSaid` is what the agent last said
    /// aloud: words that are only an echo of it are the agent's own voice
    /// coming back through the microphone, and count for nothing.
    public func userSpoke(_ text: String, agentSaid: String = "", typed: Bool = false) {
        lock.withLock {
            if !typed, Self.isEcho(text, of: agentSaid) { return }
            utterances += 1
            // "Open TextEdit", then a second later "open TextEdit and type hello": one request, heard twice.
            let time = now()
            if let last = lastAnswer, time - lastSpokeAt < 12, Self.restates(text, last.text) {
                restated = (last.index, utterances)
            }
            lastSpokeAt = time
            lastAnswer = (utterances, text)
            // Stop holds until the user asks for something new: words begun
            // before the stop do not lift it.
            if halted, typed || speechStartedSinceHalt || now() - haltedAt > 2 {
                halted = false
                speechStartedSinceHalt = false
            }
        }
    }

    /// True when the user's newest words restate what they said at
    /// `utterance`: the same request, heard a second time with more on the end.
    public func restates(_ utterance: Int) -> Bool {
        lock.withLock { restated.map { $0.from == utterance && $0.to == utterances } ?? false }
    }

    /// Whether `whole` begins with `firstHalf` (spacing and capitals aside) and goes on.
    static func restates(_ whole: String, _ firstHalf: String) -> Bool {
        let squash: (String) -> String = { String($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let whole = squash(whole), half = squash(firstHalf)
        guard half.count >= 6, whole.count > half.count else { return false }
        // The first half is often cut mid-word, so its last few letters may differ.
        return whole.hasPrefix(half) || whole.hasPrefix(String(half.prefix(half.count * 4 / 5)))
    }

    /// How many times the user has spoken. For tests and the timeline.
    public var utteranceCount: Int { lock.withLock { utterances } }

    // MARK: - The spoken yes

    /// Whether the risky action named by `key` may run now. `verb` is what it
    /// does ("send"), so "send it please" counts as a yes.
    public func review(_ key: String, verb: String) -> Verdict {
        lock.withLock {
            let time = now()
            asked = asked.filter { time - $0.value.at <= window }
            if let question = asked[key], let answer = lastAnswer, answer.index > question.atUtterance, answer.index != spentUtterance {
                switch Self.answer(answer.text, verb: verb) {
                case .yes:
                    asked[key] = nil
                    spentUtterance = answer.index
                    return .go
                case .no:
                    asked[key] = nil
                    spentUtterance = answer.index
                    return .refused
                case .unclear:
                    break
                }
            }
            asked[key] = Asked(atUtterance: utterances, at: time)
            return .ask
        }
    }

    /// Whether a question for `key` is open. Used to avoid typing text twice
    /// when the repeat call arrives.
    public func isAsked(_ key: String) -> Bool {
        lock.withLock { asked[key].map { now() - $0.at <= window } ?? false }
    }

    enum Answer { case yes, no, unclear }

    static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "yea", "ya", "sure", "ok", "okay", "confirm", "confirmed", "please", "proceed", "correct",
        "absolutely", "definitely", "affirmative", "certainly", "alright", "fine", "si", "oui", "ja", "aye",
    ]
    static let yesPhrases = ["go ahead", "do it", "go for it", "of course", "all right", "why not", "that s right", "sounds good"]
    static let noWords: Set<String> = ["no", "nope", "nah", "dont", "don", "not", "stop", "cancel", "wait", "never", "nevermind", "negative", "hold"]
    static let harmlessNo = ["no problem", "no worries", "why not"]

    /// A plain reading of the user's answer. No wins over yes: "no, don't send it".
    static func answer(_ text: String, verb: String) -> Answer {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var phrase = " " + words.joined(separator: " ") + " "
        let saidYesPhrase = yesPhrases.contains { phrase.contains(" " + $0 + " ") }
        for harmless in harmlessNo { phrase = phrase.replacingOccurrences(of: " " + harmless + " ", with: " ") }
        let rest = phrase.split(separator: " ").map(String.init)
        if rest.contains(where: noWords.contains) { return .no }
        if saidYesPhrase || words.contains(where: yesWords.contains) { return .yes }
        // "send it", "delete it please": the action itself, said back as an order.
        if !verb.isEmpty, words.count <= 6, words.contains(where: { $0 == verb || $0.hasPrefix(verb) }) { return .yes }
        return .unclear
    }

    /// True when every word the microphone heard is in what the agent just
    /// said: its own question coming back, not an answer.
    static func isEcho(_ heard: String, of said: String) -> Bool {
        let split: (String) -> [String] = { $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
        let heardWords = split(heard), saidWords = Set(split(said))
        guard heardWords.count >= 2, !saidWords.isEmpty else { return false }
        return heardWords.allSatisfy(saidWords.contains)
    }

    // MARK: - Stop

    /// Esc twice. Nothing acts until the user asks for something new.
    public func halt() {
        lock.withLock {
            halted = true
            haltedAt = now()
            speechStartedSinceHalt = false
            asked.removeAll()
        }
    }

    public var isHalted: Bool { lock.withLock { halted } }

    // MARK: - The user's hands

    /// The app saw the user touch the mouse or keyboard.
    public func userActive() {
        lock.withLock { lastActivity = now() }
    }

    public var secondsSinceUserActivity: TimeInterval { lock.withLock { now() - lastActivity } }
}
