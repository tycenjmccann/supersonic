// A stub socket stands in for the Bedrock WebSocket. Server frames are built
// the way the service frames them; what the session sends is decoded the same
// way (signed envelope, then the frame inside it).
//
// Time is a clock the test owns: the session gets no keeper task (`tick` nil)
// and the test calls `tick()` itself, so nothing depends on how fast the
// machine is. The only real waiting is for the reader task to take a frame
// off the stub, with a condition and a generous limit.
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

let testSystem = "You are SuperSonic. You cannot see the screen."
let testTools = [
    ToolSpec(
        name: "act", description: "Run command lines.",
        schema: ["type": "object", "properties": ["lines": ["type": "array"]], "required": ["lines"]])
]
let testHost = "bedrock-runtime.us-east-1.amazonaws.com"
/// 40 ms of loud audio at 24 kHz, the size the app sends.
let speech = Data([UInt8](repeating: 0, count: 1920).enumerated().map { $0.offset % 2 == 0 ? 0x00 : 0x20 })
let never = 1e9

func serverFrame(_ kind: String, _ body: JSONValue = [:]) -> Data { SonicWire.pack(SonicWire.event(kind, body)) }

/// Any JSON at all in the place of a model event.
func oddFrame(_ json: String) -> Data {
    EventStream.encode(headers: SonicWire.innerHeaders, payload: Data(#"{"bytes":"\#(Data(json.utf8).base64EncodedString())"}"#.utf8))
}

func exceptionFrame(_ kind: String, _ message: String) -> Data {
    EventStream.encode(
        headers: [(":message-type", .string("exception")), (":exception-type", .string(kind))],
        payload: Data(JSONValue.object(["message": .string(message)]).json.utf8))
}

func pcm(samples: Int, value: UInt8 = 1) -> Data {
    Data((0..<samples * 2).map { $0 % 2 == 0 ? value : 0 })
}

/// What the session needs of a WebSocket: send, receive, close.
final class StubSocket: SonicSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Data] = []
    private var isClosed = false
    private var isStalled = false
    private var isGated = false
    private var endsAtOnce = false
    private var calls = 0
    private let inbox = SocketInbox()

    init(_ first: Data...) {
        for frame in first { inbox.push(frame) }
    }

    func send(_ data: Data) async throws {
        let (closed, stalled) = lock.withLock { () -> (Bool, Bool) in
            calls += 1
            return (isClosed, isStalled)
        }
        if closed { throw SocketClosed() }
        if stalled { try await Task.sleep(nanoseconds: 600_000_000_000) }  // takes no more data, and says nothing about it
        while lock.withLock({ isGated }) { try await Task.sleep(nanoseconds: 1_000_000) }  // a slow uplink
        lock.withLock { frames.append(data) }
        // A service that has nothing left to say answers the end the moment it is written.
        if lock.withLock({ endsAtOnce }), kinds().last == "sessionEnd" { push("completionEnd") }
    }

    func receive(timeout: Double?) async throws -> Data? { try await inbox.next(timeout: timeout) }

    func close() async {
        lock.withLock { isClosed = true }
        inbox.fail(SocketClosed())
    }

    // MARK: What a test does to it

    var closed: Bool { lock.withLock { isClosed } }
    var sendCalls: Int { lock.withLock { calls } }
    var sent: [Data] { lock.withLock { frames } }

    func push(_ kind: String, _ body: JSONValue = [:]) { inbox.push(serverFrame(kind, body)) }
    func push(frame: Data) { inbox.push(frame) }
    /// The connection goes away: reads fail, and so does every later send.
    func drop() {
        lock.withLock { isClosed = true }
        inbox.fail(SocketClosed())
    }
    /// The reader fails in a way nobody planned for.
    func fail(_ error: Error) { inbox.fail(error) }
    /// Gone, and the reader has not noticed yet.
    func dieSilently() { lock.withLock { isClosed = true } }
    func stall() { lock.withLock { isStalled = true } }
    func gate(_ on: Bool) { lock.withLock { isGated = on } }
    /// `completionEnd` comes back as `sessionEnd` is written, before whoever wrote it can begin to read.
    func answerTheEndAtOnce() { lock.withLock { endsAtOnce = true } }

    // MARK: What it was sent

    func envelopes() -> [EventMessage] { sent.flatMap { (try? decodeAll($0)) ?? [] } }

    func events() -> [(kind: String, body: JSONValue)] {
        envelopes().compactMap { envelope in
            guard let inner = try? decodeAll(envelope.payload).first else { return nil }
            for (name, value) in SonicWire.innerHeaders where inner.headers[name] != value { return nil }
            guard let encoded = inner.json["bytes"] as? String, let data = Data(base64Encoded: encoded),
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                let event = object["event"] as? [String: Any], event.count == 1, let kind = event.keys.first
            else { return nil }
            return (kind, JSONValue(any: event[kind] ?? NSNull()))
        }
    }

    func kinds() -> [String] { events().map(\.kind) }

    func texts() -> [String] { events().filter { $0.kind == "textInput" }.compactMap { $0.body["content"]?.string } }

    func audio() -> [Data] {
        events().filter { $0.kind == "audioInput" }.compactMap { $0.body["content"]?.string.flatMap { Data(base64Encoded: $0) } }
    }

    /// What was sent before the microphone was opened: session, prompt, system prompt, history.
    func setup() -> [(kind: String, body: JSONValue)] {
        let all = events()
        let end = all.firstIndex { $0.kind == "contentStart" && $0.body["type"]?.string == "AUDIO" } ?? all.count
        return Array(all[..<end])
    }

    /// The turns replayed to this stream after the system prompt.
    func history() -> [Turn] {
        let roles = setup().filter { $0.kind == "contentStart" && $0.body["type"]?.string == "TEXT" }.compactMap { $0.body["role"]?.string }
        let texts = setup().filter { $0.kind == "textInput" }.compactMap { $0.body["content"]?.string }
        return Array(zip(roles, texts).map { Turn($0, $1) }.dropFirst())
    }

    func endedPolitely() -> Bool {
        closed && Array(kinds().filter { $0 != "audioInput" }.suffix(3)) == ["contentEnd", "promptEnd", "sessionEnd"]
    }

    func silenceSeconds() -> Double {
        Double(audio().filter { chunk in chunk.allSatisfy { $0 == 0 } }.reduce(0) { $0 + $1.count }) / 2 / Double(SonicWire.rate)
    }
}

/// Hands out the prepared sockets in order and records the URLs. An error in
/// the list is thrown instead, as a failed dial.
final class Dialer: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Any]
    private var seen: [String] = []
    /// Runs before each dial but the first (to make one slow, or to interrupt it).
    var beforeRedial: (@Sendable () async -> Void)?

    init(_ items: [Any]) { self.items = items }

    var urls: [String] { lock.withLock { seen } }

    func dial(_ url: URL) async throws -> SonicSocket {
        let earlier = lock.withLock { () -> Int in
            seen.append(url.absoluteString)
            return seen.count - 1
        }
        if earlier > 0, let beforeRedial { await beforeRedial() }
        let item = lock.withLock { items.isEmpty ? nil : items.removeFirst() }
        if let socket = item as? StubSocket { return socket }
        throw (item as? Error) ?? SonicDialError.unreachable
    }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 1000.0

    var t: Double { lock.withLock { time } }

    @discardableResult func step(_ seconds: Double) -> Double {
        lock.withLock {
            time += seconds
            return time
        }
    }
}

/// Collects a session's events as they come.
final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [VoiceEvent] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<VoiceEvent>) {
        task = Task { [weak self] in
            for await event in stream { self?.lock.withLock { self?.events.append(event) } }
        }
    }

    var got: [VoiceEvent] { lock.withLock { events } }

    /// Short names of the events, usage aside unless asked for.
    func tags(usage: Bool = false) -> [String] { got.map(\.tag).filter { usage || $0 != "usage" } }

    /// The same without the passing notes about renewals and reconnects.
    func plain() -> [String] { tags().filter { $0 != "notice" } }

    var notices: [String] {
        got.compactMap {
            if case .notice(let text) = $0 { return text }
            return nil
        }
    }

    var errors: [String] {
        got.compactMap {
            if case .error(let text) = $0 { return text }
            return nil
        }
    }

    func saw(_ tag: String, _ count: Int = 1, sourceLocation: SourceLocation = #_sourceLocation) async {
        let found = await until { self.got.filter { $0.tag == tag }.count >= count }
        #expect(found, "no \(tag) #\(count); got \(tags(usage: true))", sourceLocation: sourceLocation)
    }

    /// Wait for the stream to finish (after `closed`).
    func done() async {
        _ = try? await withDeadline(5) { [task] in await task?.value }
    }
}

extension VoiceEvent {
    var tag: String {
        switch self {
        case .userSpeaking(let on): return on ? "speaking" : "silent"
        case .userTranscript: return "heard"
        case .assistantText: return "saying"
        case .audio: return "audio"
        case .toolCall: return "tool"
        case .interrupted: return "interrupted"
        case .turnComplete: return "turn"
        case .usage: return "usage"
        case .notice: return "notice"
        case .error: return "error"
        case .closed: return "closed"
        }
    }
}

func until(_ timeout: Double = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
}

/// A session over stub sockets, with fake keys and its events collected.
struct Rig {
    let core: SonicCore
    let seen: Collector
    let dialer: Dialer
    let aws: FakeAWS

    /// Not started yet.
    static func make(
        _ sockets: [Any], clock: TestClock? = nil, region: String = "us-east-1", voice: String = "matthew",
        model: String = NovaSonicSession.defaultModel, signedIn: Bool = true, options: (inout NovaSonicOptions) -> Void = { _ in },
        internals: (inout SonicInternals) -> Void = { _ in }
    ) -> Rig {
        let aws = FakeAWS()
        if signedIn {
            aws.set("AWS_ACCESS_KEY_ID", exampleKey)
            aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        }
        let dialer = Dialer(sockets)
        var inner = SonicInternals()
        inner.connector = { try await dialer.dial($0) }
        inner.tick = nil  // no keeper task: the test ticks
        inner.firstFrame = 0.01
        inner.endWait = 0.05  // these sockets never say completionEnd unless a test makes them
        inner.recoverDelays = [0, 0, 0]
        inner.resolver = aws.resolver()
        inner.hasAPIKey = { false }
        if let clock { inner.clock = { clock.t } }
        internals(&inner)
        var chosen = NovaSonicOptions()
        options(&chosen)
        let core = SonicCore(
            settings: AWSSettings(region: region), voice: voice, model: model, options: chosen, internals: inner)
        return Rig(core: core, seen: Collector(core.events), dialer: dialer, aws: aws)
    }

    /// Connected on the first socket.
    static func start(
        _ sockets: [Any], clock: TestClock? = nil, options: (inout NovaSonicOptions) -> Void = { _ in },
        internals: (inout SonicInternals) -> Void = { _ in }
    ) async throws -> Rig {
        let rig = make(sockets, clock: clock, options: options, internals: internals)
        try await rig.core.start(system: testSystem, tools: testTools)
        return rig
    }

    func uses(_ socket: StubSocket) async -> Bool { await core.link?.socket === socket }

    func switched(to socket: StubSocket, sourceLocation: SourceLocation = #_sourceLocation) async {
        let found = await until { await uses(socket) }
        #expect(found, "the session never moved to the next stream", sourceLocation: sourceLocation)
    }

    func tick(_ clock: TestClock, late: Double = 0) async { await core.tick(clock.t, late: late) }

    func finish() async {
        await core.stop()
        await seen.done()
    }
}

extension SonicCore {
    /// From now on, wait this long for a refusal after setting a stream up.
    func wait(forFirstFrame seconds: Double) { internals.firstFrame = seconds }
}

// MARK: What the service sends for the usual moments

func userTurn(_ socket: StubSocket, _ text: String, id: String = "u1") {
    socket.push("userSpeechStart", ["inputAudioOffsetMs": 320])
    socket.push("userSpeechEnd", ["inputAudioOffsetMs": 3040])
    socket.push(
        "contentStart", ["contentId": .string(id), "type": "TEXT", "role": "USER", "additionalModelFields": #"{"generationStage":"FINAL"}"#])
    socket.push("textOutput", ["contentId": .string(id), "role": "USER", "content": .string(text)])
    socket.push("contentEnd", ["contentId": .string(id), "type": "TEXT", "stopReason": "PARTIAL_TURN"])
}

func speculative(_ socket: StubSocket, _ text: String, id: String = "a") {
    let block = JSONValue.string(id + "s")
    socket.push(
        "contentStart", ["contentId": block, "type": "TEXT", "role": "ASSISTANT", "additionalModelFields": #"{"generationStage":"SPECULATIVE"}"#])
    socket.push("textOutput", ["contentId": block, "role": "ASSISTANT", "content": .string(text)])
    socket.push("contentEnd", ["contentId": block, "type": "TEXT", "stopReason": "PARTIAL_TURN"])
}

func spokenReply(_ socket: StubSocket, _ text: String, audio: Data = pcm(samples: 240), id: String = "a") {
    speculative(socket, text, id: id)
    let voice = JSONValue.string(id + "a")
    socket.push("contentStart", ["contentId": voice, "type": "AUDIO", "role": "ASSISTANT"])
    socket.push("audioOutput", ["contentId": voice, "content": .string(audio.base64EncodedString())])
    socket.push("contentEnd", ["contentId": voice, "type": "AUDIO", "stopReason": "END_TURN"])
    let final = JSONValue.string(id + "f")
    socket.push(
        "contentStart", ["contentId": final, "type": "TEXT", "role": "ASSISTANT", "additionalModelFields": #"{"generationStage":"FINAL"}"#])
    socket.push("textOutput", ["contentId": final, "role": "ASSISTANT", "content": .string(text)])
    socket.push("contentEnd", ["contentId": final, "type": "TEXT", "stopReason": "END_TURN"])
}

func toolUse(_ socket: StubSocket, _ id: String, name: String = "act", content: String = #"{"lines":["press enter"]}"#) {
    socket.push("contentStart", ["contentId": .string(id), "type": "TOOL", "role": "TOOL"])
    socket.push("toolUse", ["contentId": .string(id), "toolName": .string(name), "toolUseId": .string(id), "content": .string(content)])
    socket.push("contentEnd", ["contentId": .string(id), "type": "TOOL", "stopReason": "TOOL_USE"])
}

func twoSecondsOfVoice(_ socket: StubSocket, id: String = "v") {
    socket.push("contentStart", ["contentId": .string(id), "type": "AUDIO", "role": "ASSISTANT"])
    socket.push("audioOutput", ["contentId": .string(id), "content": .string(pcm(samples: 48000).base64EncodedString())])
}

func endOfVoice(_ socket: StubSocket, id: String = "v") {
    socket.push("contentEnd", ["contentId": .string(id), "type": "AUDIO", "stopReason": "END_TURN"])
}
