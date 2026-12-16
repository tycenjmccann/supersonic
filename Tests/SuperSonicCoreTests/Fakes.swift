// Stand-ins for the four contracts, so the core is tested offline: a Mac
// that records what was done to it, a vision model with set answers, a voice
// session the test drives event by event, and a speaker that records.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

/// A clock the test owns. Time stands still until the test moves it or the
/// code under test pauses on it: a pause passes at once and moves the clock
/// by its length. So "wait half a second" costs nothing, always comes out
/// the same, and how long was waited can be read off afterwards.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = 1_000.0
    private var hook: (@Sendable () -> Void)?

    var now: Double { lock.withLock { time } }

    func advance(by seconds: Double) { lock.withLock { time += max(0, seconds) } }

    /// Called every time something pauses on the clock, after the pause has passed:
    /// what the world does meanwhile ("the user keeps moving the mouse").
    func whenSleeping(_ body: @escaping @Sendable () -> Void) { lock.withLock { hook = body } }

    /// The clock as the agent takes it.
    var agentClock: AgentClock {
        AgentClock(now: { self.now }, sleep: { seconds in
            self.advance(by: seconds)
            self.lock.withLock { self.hook }?()
            await Task.yield()
        })
    }
}

/// Something held back until the test lets it go: a press that has not come
/// back yet, a vision model still thinking. Tests use it instead of timed
/// delays, so "while the tool is still running" is a fact, not a race.
final class Hold: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// Returns when released. With `giveUpOnCancel`, also when the waiting task is cancelled
    /// (a network call does; an app that has stopped answering does not).
    func wait(giveUpOnCancel: Bool = false) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let go = lock.withLock { () -> Bool in
                    if open || (giveUpOnCancel && Task.isCancelled) { return true }
                    waiting[id] = done
                    return false
                }
                if go { done.resume() }
            }
        } onCancel: {
            if giveUpOnCancel { lock.withLock { waiting.removeValue(forKey: id) }?.resume() }
        }
    }

    func release() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            open = true
            let all = Array(waiting.values)
            waiting = [:]
            return all
        }
        all.forEach { $0.resume() }
    }
}

/// A Mac that keeps a log and a pretend screen. Typing lands in the field
/// with the cursor, so tests can check what the screen ends up showing.
final class FakeMac: MacControlling, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: TestClock?
    private var begun: [String] = []
    private var holds: [(String, Hold)] = []
    private var startHook: (@Sendable (String) -> Void)?
    private var lasts = 0.0
    private var later: (left: Int, screen: ScreenSnapshot)?
    private var laterAfter: [(String, Int, ScreenSnapshot)] = []
    private var current: ScreenSnapshot
    private var lines: [String] = []
    private var stamp = 0
    private var selectAll = false
    private var restless = false
    private var redraw: (@Sendable (ScreenSnapshot, Int) -> ScreenSnapshot)?
    private var keyHook: (@Sendable (String, ScreenSnapshot) -> ScreenSnapshot?)?
    private var allowed = MacPermissions(accessibility: true, screenRecording: true)
    private var screenAfter: [(String, ScreenSnapshot)] = []
    private var errors: [(String, MacControlError)] = []

    init(_ screen: ScreenSnapshot, clock: TestClock? = nil) {
        current = screen
        self.clock = clock
    }

    var screen: ScreenSnapshot {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    /// Everything asked of it, in order.
    var log: [String] { lock.withLock { lines } }
    /// Only what changed the Mac.
    var actions: [String] { log.filter { !$0.hasPrefix("snapshot") && !$0.hasPrefix("screenshot") } }
    var snapshots: Int { log.filter { $0 == "snapshot" }.count }
    var permissions: MacPermissions {
        get { lock.withLock { allowed } }
        set { lock.withLock { allowed = newValue } }
    }
    /// After an action whose log line starts with `prefix`, the screen becomes this.
    func after(_ prefix: String, show screen: ScreenSnapshot) { lock.withLock { screenAfter.append((prefix, screen)) } }
    /// An action whose log line starts with `prefix` fails with these words and does nothing.
    func fail(_ prefix: String, _ words: String) { lock.withLock { errors.append((prefix, MacControlError(words))) } }
    /// The same, but the new screen shows only after that many more snapshots: a page that takes a moment to load.
    func after(_ prefix: String, show screen: ScreenSnapshot, afterSnapshots count: Int) {
        lock.withLock { laterAfter.append((prefix, count, screen)) }
    }
    /// After that many more snapshots, the screen becomes this: an app that was too busy to answer at first.
    func showAfterSnapshots(_ count: Int, _ screen: ScreenSnapshot) { lock.withLock { later = (count, screen) } }
    /// What each key does to the screen: a program that answers the keyboard. Nil leaves the screen as it is.
    func onKey(_ body: @escaping @Sendable (String, ScreenSnapshot) -> ScreenSnapshot?) { lock.withLock { keyHook = body } }
    /// What each read of the screen shows, given what is there and how many reads there have been: a clock that runs.
    func eachSnapshot(_ body: @escaping @Sendable (ScreenSnapshot, Int) -> ScreenSnapshot) { lock.withLock { redraw = body } }
    /// Every snapshot differs from the one before: a program that redraws without end.
    func neverStill() { lock.withLock { restless = true } }
    /// Every action lasts this long on the test's clock.
    func takes(_ seconds: Double) { lock.withLock { lasts = seconds } }
    /// Actions whose log line starts with `prefix` do not come back until the hold is released,
    /// whatever happens to the task that asked: an app that has stopped answering.
    func hold(_ prefix: String) -> Hold {
        let hold = Hold()
        lock.withLock { holds.append((prefix, hold)) }
        return hold
    }
    /// Called as each action begins, before it does anything.
    func onStart(_ body: @escaping @Sendable (String) -> Void) { lock.withLock { startHook = body } }
    /// Actions that have begun, finished or not.
    var started: [String] { lock.withLock { begun } }

    private func act(_ line: String, _ change: ((inout ScreenSnapshot) -> Void)? = nil) async throws {
        let (hook, hold, lasts) = lock.withLock { () -> ((@Sendable (String) -> Void)?, Hold?, Double) in
            begun.append(line)
            return (startHook, holds.first(where: { line.hasPrefix($0.0) })?.1, self.lasts)
        }
        hook?(line)
        if let hold { await hold.wait() }
        if lasts > 0 { clock?.advance(by: lasts) }
        try lock.withLock {
            if let error = errors.first(where: { line.hasPrefix($0.0) })?.1 {
                lines.append("failed " + line)
                throw error
            }
            lines.append(line)
            change?(&current)
            if let next = screenAfter.first(where: { line.hasPrefix($0.0) })?.1 { current = next }
            if let next = laterAfter.first(where: { line.hasPrefix($0.0) }) { later = (next.1, next.2) }
        }
    }

    private static func with(_ s: ScreenSnapshot, _ elements: [ScreenElement]) -> ScreenSnapshot {
        ScreenSnapshot(app: s.app, bundleID: s.bundleID, pid: s.pid, windowTitle: s.windowTitle, windowFrame: s.windowFrame, elements: elements, takenAt: s.takenAt)
    }

    private static func copy(_ e: ScreenElement, value: String? = nil, focused: Bool? = nil) -> ScreenElement {
        ScreenElement(id: e.id, role: e.role, label: e.label, value: value ?? e.value, frame: e.frame, enabled: e.enabled,
                      focused: focused ?? e.focused, canPress: e.canPress, canType: e.canType)
    }

    private func putCursor(in element: ScreenElement, _ s: inout ScreenSnapshot) {
        guard element.canType else { return }
        s = Self.with(s, s.elements.map { Self.copy($0, focused: $0.id == element.id) })
    }

    func snapshot() async -> ScreenSnapshot {
        lock.withLock {
            lines.append("snapshot")
            stamp += 1
            if restless { current = Self.with(current, current.elements.map { $0.canType ? Self.copy($0, value: "tick \(stamp)") : $0 }) }
            // A new snapshot each time, as the real Mac module makes.
            let shown = redraw?(current, stamp) ?? current
            let taken = ScreenSnapshot(app: shown.app, bundleID: shown.bundleID, pid: shown.pid, windowTitle: shown.windowTitle,
                                       windowFrame: shown.windowFrame, elements: shown.elements,
                                       takenAt: Date(timeIntervalSince1970: 2_000 + Double(stamp)))
            if let waiting = later {
                later = waiting.left <= 1 ? nil : (waiting.left - 1, waiting.screen)
                if waiting.left <= 1 { current = waiting.screen }
            }
            return taken
        }
    }

    func screenshot(windowOnly: Bool) async throws -> Screenshot {
        try await act("screenshot " + (windowOnly ? "window" : "screen"))
        return Screenshot(jpeg: Data([0xFF, 0xD8]), pixelSize: CGSize(width: 1800, height: 1200), frame: screen.windowFrame)
    }

    func press(_ element: ScreenElement) async throws {
        try await act("press \(element.id) \(element.label)") { self.putCursor(in: element, &$0) }
    }

    func focus(_ element: ScreenElement) async throws {
        try await act("focus \(element.id) \(element.label)") { self.putCursor(in: element, &$0) }
    }

    func click(at point: CGPoint, count: Int, right: Bool) async throws {
        try await act("click \(Int(point.x)),\(Int(point.y)) x\(count)" + (right ? " right" : ""))
    }

    func type(_ text: String) async throws {
        try await act("type \(text)") { s in
            let replace = self.selectAll
            self.selectAll = false
            s = Self.with(s, s.elements.map { $0.focused && $0.canType ? Self.copy($0, value: (replace ? "" : $0.value) + text) : $0 })
        }
    }

    func key(_ combo: String) async throws {
        try await act("key \(combo)") { screen in
            if combo == "cmd+a" { self.selectAll = true }
            if let next = self.keyHook?(combo, screen) { screen = next }
        }
    }

    func scroll(dx: Int, dy: Int, at point: CGPoint?) async throws {
        try await act("scroll \(dx),\(dy)" + (point.map { " at \(Int($0.x)),\(Int($0.y))" } ?? ""))
    }

    func open(app name: String) async throws -> String {
        try await act("open app \(name)")
        return name
    }

    func open(url: URL) async throws {
        try await act("open url \(url.isFileURL ? "file:" + url.lastPathComponent : url.absoluteString)")
    }
}

final class FakeSight: Sight, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    private var reply = "The logo is blue."
    private var where_: CGPoint?
    private var broken: Error?
    private var held: Hold?
    private var begun = 0

    var questions: [String] { lock.withLock { asked } }
    var answer: String {
        get { lock.withLock { reply } }
        set { lock.withLock { reply = newValue } }
    }
    var point: CGPoint? {
        get { lock.withLock { where_ } }
        set { lock.withLock { where_ = newValue } }
    }
    func breakWith(_ error: Error) { lock.withLock { broken = error } }
    /// Questions are not answered until the hold is released, or the asking task is cancelled:
    /// a model that is still thinking.
    func hold() -> Hold {
        let hold = Hold()
        lock.withLock { held = hold }
        return hold
    }
    /// How many questions have been put, answered or not.
    var started: Int { lock.withLock { begun } }

    func ask(_ question: String, about shot: Screenshot) async throws -> String {
        let (hold, error) = lock.withLock { () -> (Hold?, Error?) in
            begun += 1
            return (held, broken)
        }
        if let hold {
            await hold.wait(giveUpOnCancel: true)
            try Task.checkCancellation()
        }
        if let error { throw error }
        return lock.withLock {
            asked.append("ask: " + question)
            return reply
        }
    }

    func point(at target: String, in shot: Screenshot) async throws -> CGPoint? {
        let error = lock.withLock { broken }
        if let error { throw error }
        return lock.withLock {
            asked.append("point: " + target)
            return where_
        }
    }
}

/// A voice session the test plays the part of: it emits events and records what was sent to it.
final class FakeVoice: VoiceSession, @unchecked Sendable {
    let events: AsyncStream<VoiceEvent>
    private let out: AsyncStream<VoiceEvent>.Continuation
    private let lock = NSLock()
    private var sent: [String] = []
    private var prompt: (String, [ToolSpec])?
    private var startError: Error?

    init() { (events, out) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .unbounded) }

    /// Everything sent to the model, in order: "audio 640", "text ...", "result <id> <json>", "stop".
    var log: [String] { lock.withLock { sent } }
    var texts: [String] { log.filter { $0.hasPrefix("text ") }.map { String($0.dropFirst(5)) } }
    var results: [String] { log.filter { $0.hasPrefix("result ") }.map { String($0.dropFirst(7)) } }
    var started: (system: String, tools: [ToolSpec])? { lock.withLock { prompt.map { (system: $0.0, tools: $0.1) } } }
    func failToStart(_ error: Error) { lock.withLock { startError = error } }

    func emit(_ event: VoiceEvent) { out.yield(event) }
    func end() { out.finish() }

    func start(system: String, tools: [ToolSpec]) async throws {
        if let error = lock.withLock({ startError }) { throw error }
        lock.withLock { prompt = (system, tools) }
    }
    func sendAudio(_ pcm: Data) { lock.withLock { sent.append("audio \(pcm.count)") } }
    func sendText(_ text: String) async { lock.withLock { sent.append("text " + text) } }
    func sendToolResult(_ call: ToolCall, result: JSONValue) async { lock.withLock { sent.append("result \(call.id) \(result.json)") } }
    func stop() async {
        lock.withLock { sent.append("stop") }
        out.finish()
    }
}

/// A speaker that records, and plays for as long as the test says.
final class FakeAudio: AudioIO, @unchecked Sendable {
    private let lock = NSLock()
    private var input: (@Sendable (Data) -> Void)?
    private var level: (@Sendable (Float, Float) -> Void)?
    private var lines: [String] = []
    private var playing = false
    private var startError: Error?

    var onInput: (@Sendable (Data) -> Void)? {
        get { lock.withLock { input } }
        set { lock.withLock { input = newValue } }
    }
    var onLevel: (@Sendable (Float, Float) -> Void)? {
        get { lock.withLock { level } }
        set { lock.withLock { level = newValue } }
    }
    /// "start", "play 4", "flush", "stop", in order.
    var log: [String] { lock.withLock { lines } }
    var isPlaying: Bool { lock.withLock { playing } }
    func failToStart(_ error: Error) { lock.withLock { startError = error } }
    /// The speaker has run dry.
    func finishPlaying() { lock.withLock { playing = false } }

    func start() throws {
        if let error = lock.withLock({ startError }) { throw error }
        lock.withLock { lines.append("start") }
    }
    func play(_ pcm: Data) {
        lock.withLock {
            lines.append("play \(pcm.count)")
            playing = true
        }
    }
    func flush() {
        lock.withLock {
            lines.append("flush")
            playing = false
        }
    }
    func stop() { lock.withLock { lines.append("stop") } }

    /// The microphone hears something.
    func hear(_ pcm: Data) { onInput?(pcm) }
    func report(mic: Float, speaker: Float) { onLevel?(mic, speaker) }
}

/// A thread-safe list, for callbacks that arrive on other tasks.
final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

struct Plain: Error, CustomStringConvertible, LocalizedError {
    let description: String
    var errorDescription: String? { description }
}

/// Waits until `condition` holds, and records a failure if it never does.
/// The limit is only there so a broken test ends: it is long enough that a
/// busy machine never reaches it, and nothing is ever asserted about how
/// soon the condition came true.
func eventually(
    _ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @Sendable () -> Bool
) async {
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("never happened: \(what)", sourceLocation: sourceLocation)
}

/// Whether the first line that starts with `first` comes before the first that starts with `second`.
/// False when either is missing: a failed expectation, not a crash.
func comes(_ first: String, before second: String, in lines: [String]) -> Bool {
    guard let a = lines.firstIndex(where: { $0.hasPrefix(first) }), let b = lines.firstIndex(where: { $0.hasPrefix(second) }) else { return false }
    return a < b
}

extension Array {
    /// The element at `index`, or nil: tests look at results this way, so a missing result fails and does not crash.
    func at(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

func call(_ name: String, _ arguments: JSONValue = [:], id: String = UUID().uuidString) -> ToolCall {
    ToolCall(id: id, name: name, arguments: arguments)
}

extension JSONValue {
    /// A field of a tool result as text, or "" when it is not there.
    func text(_ key: String) -> String { self[key]?.string ?? "" }
    var ok: Bool { self["ok"]?.bool ?? false }
}
