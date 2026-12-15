import Foundation
import SuperSonicTypes

/// One live conversation with Amazon Nova Sonic on Amazon Bedrock.
///
/// It hears 24 kHz PCM16 mono, answers in the same, calls tools, and can be
/// interrupted by talking over it. It takes speech and text, never images.
/// The stream is renewed before the service's 8 minute limit and replaced
/// after a network drop; the app sees a `notice` for either and `closed`
/// only when it is really over. One session is one conversation: after
/// `stop()` or `closed`, make a new one.
public final class NovaSonicSession: VoiceSession, Sendable {
    public static let defaultVoice = "matthew"
    public static let defaultModel = "amazon.nova-2-5-sonic"
    /// The Regions where Nova Sonic runs.
    public static let regions = SonicText.regions
    /// Text sent with `sendText` that starts with this (or any `[... note]`
    /// tag) is a note from the app, not something the user typed: it is held
    /// until nobody is talking, because text that arrives while the model
    /// speaks cuts its reply short. The system prompt should say what such a
    /// line is.
    public static let notePrefix = SonicNotes.prefix

    public let events: AsyncStream<VoiceEvent>
    let core: SonicCore
    private let meter: MicMeter
    private let microphone: AsyncStream<Data>.Continuation

    public convenience init(settings: AWSSettings, voice: String = NovaSonicSession.defaultVoice, model: String = NovaSonicSession.defaultModel) {
        self.init(settings: settings, voice: voice, model: model, options: NovaSonicOptions())
    }

    /// With timings other than the defaults (the probe brings a renewal forward).
    public convenience init(settings: AWSSettings, voice: String, model: String, options: NovaSonicOptions) {
        self.init(settings: settings, voice: voice, model: model, options: options, internals: SonicInternals())
    }

    init(settings: AWSSettings, voice: String, model: String, options: NovaSonicOptions, internals: SonicInternals) {
        let meter = MicMeter()
        let core = SonicCore(settings: settings, voice: voice, model: model, options: options, internals: internals, meter: meter)
        self.core = core
        self.meter = meter
        self.events = core.events
        // Microphone chunks queue here so `sendAudio` never blocks; one task
        // sends them in order. A socket that stalls is replaced within five
        // seconds, so the queue stays short; past ten seconds the oldest go.
        let (chunks, microphone) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(500))
        self.microphone = microphone
        Task {
            for await pcm in chunks {
                await core.sendAudio(pcm)
                meter.done()
            }
        }
    }

    deinit {
        // Dropped without `stop()`: still leave no stream open on the service.
        microphone.finish()
        let core = core
        Task { await core.stop() }
    }

    public func start(system: String, tools: [ToolSpec]) async throws {
        try await core.start(system: system, tools: tools)
    }

    public func sendAudio(_ pcm: Data) {
        meter.add()
        if case .dropped = microphone.yield(pcm) { meter.done() }
    }

    public func sendText(_ text: String) async {
        await core.sendText(text)
    }

    public func sendToolResult(_ call: ToolCall, result: JSONValue) async {
        await core.sendToolResult(id: call.id, name: call.name, result: result)
    }

    public func stop() async {
        microphone.finish()
        await core.stop()
    }

    // MARK: For the probe and for diagnosis

    /// How often the stream was renewed or replaced, and how many frames from the service could not be read.
    public func statistics() async -> (reconnects: Int, unreadableFrames: Int) {
        (await core.reconnects, await core.malformed)
    }

    /// Close the socket under the session, the way a network drop does. The session recovers by itself.
    public func simulateNetworkDrop() async {
        await core.dropSocket()
    }
}
