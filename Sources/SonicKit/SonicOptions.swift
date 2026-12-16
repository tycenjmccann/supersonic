// The knobs of a voice session: the timings an app may change, and the
// parts only tests replace.
import Foundation
import SuperSonicTypes

/// Timings of a voice session. The defaults are the ones proven against the
/// service; the probe and the tests change them to bring a renewal forward.
public struct NovaSonicOptions: Sendable {
    /// How much silence ends the user's turn: up to 350 ms is the service's
    /// HIGH sensitivity, up to 500 MEDIUM, more LOW.
    public var silenceMs: Int? = 300
    public var maxTokens = 1024
    /// Look for a quiet moment to renew the stream from this age on (the service's cap is 480 s).
    public var renewAfter: Double = 360
    /// Renew now, quiet or not.
    public var renewBy: Double = 470
    /// No speech or text for this long: renew at a quiet moment (the service's cap is 295 s).
    public var quietAfter: Double = 270
    public var quietBy: Double = 288
    /// How long a reply that does not come can hold a renewal back.
    public var owedMax: Double = 10
    /// How long a note waits for a quiet moment before it is sent anyway.
    public var noteMax: Double = 30
    /// Quiet on the microphone for this long before silence is sent for it.
    public var fillerGap: Double = 0.2
    /// How much of the conversation a renewed stream is told.
    public var historyCharacters = 20_000
    /// Tools that read the screen. A late answer of one is never passed to a
    /// renewed stream (a screen could have written it); the model is told to ask again.
    public var observingTools: Set<String> = ["look", "see"]

    public init() {}
}

/// What only tests replace: the socket, the clock and the waits.
struct SonicInternals: Sendable {
    var connector: SonicConnector = { try await URLSessionSonicSocket.dial($0) }
    var clock: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1e9)) }
    /// The keeper's beat. Nil: no keeper task; whoever owns the clock calls `tick`.
    var tick: Double? = 0.1
    /// How long to wait for a refusal after setting a stream up.
    var firstFrame = 3.0
    /// Waits before each try to replace a dropped stream: about half a
    /// minute in all, so a laptop that was asleep has time to find its network again.
    var recoverDelays: [Double] = [0, 0.5, 1.5, 3, 5, 8, 12]
    var sendTimeout = 5.0
    /// After `sessionEnd`, how long the service is given to finish and send
    /// `completionEnd` before the socket is closed anyway.
    var endWait = 5.0
    var resolver: CredentialResolver = .shared
    /// True when the only credential on this Mac is a Bedrock API key.
    var hasAPIKey: @Sendable () -> Bool = { !(ProcessInfo.processInfo.environment["AWS_BEARER_TOKEN_BEDROCK"] ?? "").isEmpty }
}

/// Microphone chunks handed over but not yet sent, counted across threads.
final class MicMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func add() { lock.withLock { count += 1 } }
    func done() { lock.withLock { count = max(0, count - 1) } }
    var waiting: Int { lock.withLock { count } }
}

struct HeldNote {
    let id: Int
    let since: Double
    let text: String
    /// Whether it goes into the history of later streams.
    let remembered: Bool
}
