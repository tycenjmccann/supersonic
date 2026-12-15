// The contracts between SuperSonic's parts. Each module implements one of
// these and depends only on this file, so the parts can be built and tested
// on their own and swapped for fakes in tests.
import CoreGraphics
import Foundation

// MARK: - Tools

/// A tool the voice model can call. `schema` is a JSON Schema object.
public struct ToolSpec: Sendable, Equatable {
    public let name: String
    public let description: String
    public let schema: JSONValue

    public init(name: String, description: String, schema: JSONValue) {
        self.name = name
        self.description = description
        self.schema = schema
    }
}

/// One call from the voice model. `arguments` is the JSON object it sent.
public struct ToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

// MARK: - Voice

/// What comes back from the voice model, in the order it happens.
public enum VoiceEvent: Sendable, Equatable {
    /// The service hears the user start (true) or stop (false) talking.
    case userSpeaking(Bool)
    /// What the user said, once per utterance.
    case userTranscript(String)
    /// What the model is about to say, one sentence at a time.
    case assistantText(String)
    /// Voice to play: PCM16 little-endian, mono, 24 kHz.
    case audio(Data)
    case toolCall(ToolCall)
    /// The user talked over the model: stop playing at once.
    case interrupted
    case turnComplete
    case usage(inputTokens: Int, outputTokens: Int)
    /// Something worth showing but not an error ("reconnecting").
    case notice(String)
    /// A failure in plain words, with the fix where it is known.
    case error(String)
    /// The session ended. The reason is nil when the app asked for it.
    case closed(String?)
}

/// One live conversation with the voice model. It renews itself before the
/// service's time limits and reconnects after a network drop without the
/// caller noticing more than a `notice`.
public protocol VoiceSession: AnyObject, Sendable {
    /// Every event of the session. Read it from one task.
    var events: AsyncStream<VoiceEvent> { get }
    func start(system: String, tools: [ToolSpec]) async throws
    /// Microphone audio: PCM16 little-endian, mono, 24 kHz. Never blocks.
    func sendAudio(_ pcm: Data)
    /// Text the user typed, or a note from the app.
    func sendText(_ text: String) async
    func sendToolResult(_ call: ToolCall, result: JSONValue) async
    func stop() async
}

// MARK: - Audio

/// Microphone in and voice out. Echo-cancelled, so the model does not hear
/// itself on speakers and the user can talk over it.
public protocol AudioIO: AnyObject, Sendable {
    /// Microphone audio in chunks of 20 to 40 ms: PCM16 little-endian, mono, 24 kHz.
    var onInput: (@Sendable (Data) -> Void)? { get set }
    /// Levels from 0 to 1 for the display: microphone, then speaker.
    var onLevel: (@Sendable (Float, Float) -> Void)? { get set }
    func start() throws
    /// Queue voice to play: PCM16 little-endian, mono, 24 kHz.
    func play(_ pcm: Data)
    /// Drop everything queued, now (the user interrupted).
    func flush()
    var isPlaying: Bool { get }
    func stop()
}

// MARK: - The Mac

/// One thing on screen that can be read or acted on.
public struct ScreenElement: Sendable, Equatable, Identifiable {
    /// Short handle that is stable within one snapshot: "e12".
    public let id: String
    /// "button", "text field", "link", "menu item", "checkbox", "tab", "text", ...
    public let role: String
    /// What a person would call it: its title, label or placeholder.
    public let label: String
    /// Its content, if it has any (never the content of a password field).
    public let value: String
    /// Where it is, in screen points, origin at the top left of the main display.
    public let frame: CGRect
    public let enabled: Bool
    public let focused: Bool
    public let canPress: Bool
    public let canType: Bool

    public init(
        id: String, role: String, label: String, value: String = "", frame: CGRect,
        enabled: Bool = true, focused: Bool = false, canPress: Bool = false, canType: Bool = false
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.frame = frame
        self.enabled = enabled
        self.focused = focused
        self.canPress = canPress
        self.canType = canType
    }
}

/// What is in front of the user right now, read from the Accessibility tree.
public struct ScreenSnapshot: Sendable, Equatable {
    public let app: String
    public let bundleID: String
    public let pid: Int32
    public let windowTitle: String
    public let windowFrame: CGRect
    public let elements: [ScreenElement]
    public let takenAt: Date

    public init(
        app: String, bundleID: String, pid: Int32, windowTitle: String, windowFrame: CGRect,
        elements: [ScreenElement], takenAt: Date = Date()
    ) {
        self.app = app
        self.bundleID = bundleID
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowFrame = windowFrame
        self.elements = elements
        self.takenAt = takenAt
    }
}

/// A picture of the screen for the vision model.
public struct Screenshot: Sendable, Equatable {
    public let jpeg: Data
    public let pixelSize: CGSize
    /// The part of the screen it shows, in screen points (top-left origin).
    public let frame: CGRect

    public init(jpeg: Data, pixelSize: CGSize, frame: CGRect) {
        self.jpeg = jpeg
        self.pixelSize = pixelSize
        self.frame = frame
    }
}

public struct MacPermissions: Sendable, Equatable {
    public let accessibility: Bool
    public let screenRecording: Bool

    public init(accessibility: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
    }
}

public struct MacControlError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Plain words: what could not be done and why.
    public let description: String

    public init(_ description: String) { self.description = description }
}

/// Reading and operating the Mac. Every call is safe to make from any task.
public protocol MacControlling: Sendable {
    var permissions: MacPermissions { get }
    /// The frontmost window, read from the Accessibility tree. Fast (tens of ms).
    func snapshot() async -> ScreenSnapshot
    /// A picture of the frontmost window, or of the whole display it is on.
    func screenshot(windowOnly: Bool) async throws -> Screenshot
    /// Press it the way Accessibility does; if it cannot be pressed that way, click its centre.
    func press(_ element: ScreenElement) async throws
    /// Put the keyboard focus in it.
    func focus(_ element: ScreenElement) async throws
    /// A real mouse click at a point in screen points.
    func click(at point: CGPoint, count: Int, right: Bool) async throws
    /// Type text into whatever has the keyboard focus.
    func type(_ text: String) async throws
    /// A key or a combination: "return", "escape", "cmd+a", "cmd+shift+t".
    func key(_ combo: String) async throws
    /// Scroll by lines (positive `dy` is down) at a point, or where the pointer is.
    func scroll(dx: Int, dy: Int, at point: CGPoint?) async throws
    /// Open or bring forward an app by name. Returns the name it resolved to.
    func open(app name: String) async throws -> String
    func open(url: URL) async throws
}

// MARK: - Sight

/// Eyes for a voice model that has none: a vision model on Amazon Bedrock.
public protocol Sight: Sendable {
    /// A short answer in plain sentences to a question about the picture.
    func ask(_ question: String, about shot: Screenshot) async throws -> String
    /// Where the described thing is, in screen points, or nil if it is not there.
    func point(at target: String, in shot: Screenshot) async throws -> CGPoint?
}

// MARK: - AWS

/// Which AWS sign-in and Region to use. `profile` nil means the default chain.
public struct AWSSettings: Sendable, Equatable {
    public var profile: String?
    public var region: String

    public init(profile: String? = nil, region: String = "us-east-1") {
        self.profile = profile
        self.region = region
    }
}

// MARK: - The agent, as the app sees it

public enum AgentPhase: String, Sendable {
    /// Not running.
    case off
    case connecting
    /// Connected and waiting for the user.
    case listening
    /// The user is talking.
    case hearing
    /// The model is working out what to do, or a tool is running.
    case thinking
    case speaking
    /// Doing something on the Mac right now.
    case acting
    case error
}

/// Everything the on-screen display needs, as one value.
public struct AgentStatus: Sendable, Equatable {
    public var phase: AgentPhase
    /// The user's last words.
    public var heard: String
    /// What the agent is saying.
    public var saying: String
    /// What it is doing, in a few words ("Clicking Send").
    public var doing: String
    /// The thing on screen it is acting on, in screen points, for a highlight.
    public var target: CGRect?
    /// A passing note ("Reconnecting").
    public var notice: String?
    /// A failure in plain words; phase is `.error` while it is set.
    public var error: String?
    public var muted: Bool
    public var micLevel: Float
    public var speakerLevel: Float

    public init(
        phase: AgentPhase = .off, heard: String = "", saying: String = "", doing: String = "", target: CGRect? = nil,
        notice: String? = nil, error: String? = nil, muted: Bool = false, micLevel: Float = 0, speakerLevel: Float = 0
    ) {
        self.phase = phase
        self.heard = heard
        self.saying = saying
        self.doing = doing
        self.target = target
        self.notice = notice
        self.error = error
        self.muted = muted
        self.micLevel = micLevel
        self.speakerLevel = speakerLevel
    }
}

/// The running agent: voice, audio and the Mac tied together. The app starts
/// and stops it and shows its status; everything else happens inside.
public protocol AgentRunning: AnyObject, Sendable {
    /// Called on every change, on the main actor.
    var onStatus: (@MainActor @Sendable (AgentStatus) -> Void)? { get set }
    func start() async
    func stop() async
    /// Stop whatever it is doing on the Mac now and go quiet (Esc twice).
    func halt()
    func setMuted(_ muted: Bool)
    /// A request typed instead of spoken.
    func send(text: String) async
}
