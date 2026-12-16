// What the user has chosen, kept in UserDefaults. Nothing secret is ever
// stored: an AWS profile is a name, not a key.
//
// The store sits behind a small protocol so tests, the picture mode and the
// smoke run use memory instead and never write to the user's preferences.
import Foundation
import SuperSonicTypes

protocol KeyValueStore: AnyObject {
    func string(_ key: String) -> String?
    func double(_ key: String) -> Double?
    func bool(_ key: String) -> Bool
    func set(_ value: Any?, for key: String)
}

final class MemoryStore: KeyValueStore {
    private var values: [String: Any] = [:]
    init(_ values: [String: Any] = [:]) { self.values = values }
    func string(_ key: String) -> String? { values[key] as? String }
    func double(_ key: String) -> Double? { values[key] as? Double }
    func bool(_ key: String) -> Bool { values[key] as? Bool ?? false }
    func set(_ value: Any?, for key: String) { values[key] = value }
    /// Everything that has been stored, for the check that nothing secret ever is.
    var keys: [String] { values.keys.sorted() }
}

final class DefaultsStore: KeyValueStore {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }
    func string(_ key: String) -> String? { defaults.string(forKey: key) }
    func double(_ key: String) -> Double? { defaults.object(forKey: key) as? Double }
    func bool(_ key: String) -> Bool { defaults.bool(forKey: key) }
    func set(_ value: Any?, for key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// What a session is started with. When it changes, the next Start builds new parts.
struct SessionConfig: Equatable, Sendable {
    var aws: AWSSettings
    var voice: String
    /// Nil leaves the choice of vision model to SonicKit.
    var visionModel: String?
    /// The user's own notes about their Mac, told to the voice model with its instructions.
    var notes = ""
}

@MainActor
final class AppSettings: ObservableObject {
    enum Key {
        static let profile = "aws.profile"
        static let region = "aws.region"
        static let voice = "voice"
        static let vision = "vision.model"
        static let anchor = "display.anchor"
        static let unitX = "display.unit.x"
        static let unitY = "display.unit.y"
        static let toggle = "hotkey.toggle"
        static let mute = "hotkey.mute"
        static let finished = "onboarding.finished"
        static let awsConfirmed = "onboarding.awsConfirmed"
        /// True: each session writes a log file on this Mac. Off unless the user turns it on.
        static let sessionLog = "log.sessions"
        /// What the user wants SuperSonic to know about this Mac, in their words.
        static let notes = "notes"
        static func asked(_ step: OnboardingStep) -> String { "onboarding.asked.\(step.rawValue)" }
    }

    private let store: KeyValueStore

    /// Nil means "whatever the AWS default chain finds".
    @Published var awsProfile: String? { didSet { store.set(awsProfile, for: Key.profile) } }
    @Published var awsRegion: String { didSet { store.set(awsRegion, for: Key.region) } }
    @Published var voice: String { didSet { store.set(voice, for: Key.voice) } }
    @Published var visionModel: String { didSet { store.set(visionModel, for: Key.vision) } }
    @Published var placement: HUDPlacement {
        didSet {
            store.set(placement.anchor.rawValue, for: Key.anchor)
            store.set(Double(placement.unit.x), for: Key.unitX)
            store.set(Double(placement.unit.y), for: Key.unitY)
        }
    }
    @Published var onboardingFinished: Bool { didSet { store.set(onboardingFinished, for: Key.finished) } }
    @Published var awsConfirmed: Bool { didSet { store.set(awsConfirmed, for: Key.awsConfirmed) } }
    /// What the switch in Settings shows. A session asks `sessionLogIsOn` instead, so that the stored value counts.
    @Published var keepsSessionLog: Bool { didSet { store.set(keepsSessionLog, for: Key.sessionLog) } }
    /// What the box in Settings shows. A session asks `notesNow` instead, so that the stored value counts.
    @Published var notes: String { didSet { store.set(notes.isEmpty ? nil : notes, for: Key.notes) } }

    /// Shown, not edited, in Settings. Change one with
    /// `defaults write app.supersonic.mac hotkey.toggle "ctrl+shift+s"` (and `hotkey.mute`), then start the app again.
    let toggleHotkey: Hotkey
    let muteHotkey: Hotkey
    /// Why a stored shortcut was not used, in plain words, or nil.
    let hotkeyProblem: String?

    init(store: KeyValueStore) {
        self.store = store
        let profile = store.string(Key.profile)?.trimmingCharacters(in: .whitespaces)
        awsProfile = (profile?.isEmpty ?? true) ? nil : profile
        // A value that is not on the list (an old build, a typo in `defaults write`) falls back instead of failing later.
        let region = store.string(Key.region) ?? ""
        awsRegion = Catalog.isRegion(region) ? region : Catalog.defaultRegion
        // A voice the service does not know would make every session fail: an unknown one becomes the default.
        voice = Catalog.voice(store.string(Key.voice) ?? "")
        let vision = store.string(Key.vision) ?? ""
        visionModel = vision.isEmpty ? Catalog.automaticVision : vision
        let anchor = HUDAnchor(rawValue: store.string(Key.anchor) ?? "") ?? HUDPlacement.standard.anchor
        let unit = CGPoint(x: store.double(Key.unitX) ?? 0.5, y: store.double(Key.unitY) ?? 1)
        placement = HUDPlacement(anchor: anchor, unit: unit)
        onboardingFinished = store.bool(Key.finished)
        awsConfirmed = store.bool(Key.awsConfirmed)
        keepsSessionLog = store.bool(Key.sessionLog)
        notes = store.string(Key.notes) ?? ""

        var problem: String?
        func hotkey(_ key: String, fallback: Hotkey) -> Hotkey {
            guard let text = store.string(key), !text.isEmpty else { return fallback }
            do { return try Hotkey(parsing: text) } catch {
                problem = "The shortcut \"\(text)\" was not used. \(error) Using \(fallback.display)."
                return fallback
            }
        }
        var toggle = hotkey(Key.toggle, fallback: .defaultToggle)
        let mute = hotkey(Key.mute, fallback: .defaultMute)
        if toggle == mute {
            // One shortcut cannot do both jobs.
            toggle = mute == .defaultToggle ? .defaultMute : .defaultToggle
            problem = "Start and Mute had the same shortcut. Start uses \(toggle.display)."
        }
        toggleHotkey = toggle
        muteHotkey = mute
        hotkeyProblem = problem
    }

    var aws: AWSSettings { AWSSettings(profile: awsProfile, region: awsRegion) }

    /// Whether the session that is starting now keeps a log. Read from the store each time, so a change made
    /// outside the app (`defaults write app.supersonic.mac log.sessions -bool true`) counts from the next Start.
    var sessionLogIsOn: Bool { store.bool(Key.sessionLog) }

    /// Settings is opening: show what is stored now, in case it was changed outside the app.
    func refreshSessionLog() {
        let stored = store.bool(Key.sessionLog)
        if stored != keepsSessionLog { keepsSessionLog = stored }
    }

    var session: SessionConfig {
        SessionConfig(aws: aws, voice: Catalog.voice(voice), visionModel: Catalog.visionModel(visionModel), notes: notesNow)
    }

    /// The notes the session that is starting now is given. Read from the store each time, so a change made
    /// outside the app (`defaults write app.supersonic.mac notes "..."`) counts from the next Start.
    var notesNow: String { (store.string(Key.notes) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether macOS has already been asked for a permission. After the
    /// first time it will not show its prompt again, so the window's words
    /// change from "Allow" to "turn on the switch".
    func asked(_ step: OnboardingStep) -> Bool { store.bool(Key.asked(step)) }
    func markAsked(_ step: OnboardingStep) { store.set(true, for: Key.asked(step)) }
}
