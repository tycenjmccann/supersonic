// Two small helpers for the session.
import Foundation
import SuperSonicTypes

/// Lets the tool runner report progress to, and ask a question of, a session that did not exist yet when the runner was made.
final class ProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (@Sendable (ToolProgress) -> Void)?

    var handler: (@Sendable (ToolProgress) -> Void)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func send(_ update: ToolProgress) { handler?(update) }

    /// Whether more tool calls are waiting behind the one that is running.
    private var asksWaiting: (@Sendable () -> Bool)?
    var waiting: (@Sendable () -> Bool)? {
        get { lock.withLock { asksWaiting } }
        set { lock.withLock { asksWaiting = newValue } }
    }
    func moreWaiting() -> Bool { waiting?() ?? false }
}

/// The first of: the tool's result, the time limit, or stop. Whatever comes after is dropped.
final class FirstResult: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<JSONValue, Never>?
    private var early: JSONValue?
    private var done = false
    private var timer: Task<Void, Never>?

    func first(of task: Task<JSONValue, Never>, limit: TimeInterval) async -> JSONValue {
        await withCheckedContinuation { continuation in
            let timer = Task {
                try? await Task.sleep(for: .seconds(limit))
                if !Task.isCancelled, self.finish(Reply.fail("That took too long and was given up.")) { task.cancel() }
            }
            let already: JSONValue? = lock.withLock {
                if let early { return early }
                waiting = continuation
                self.timer = timer
                return nil
            }
            if let already {
                timer.cancel()
                continuation.resume(returning: already)
                return
            }
            Task { self.finish(await task.value) }
        }
    }

    /// True when this value was the first.
    @discardableResult
    func finish(_ value: JSONValue) -> Bool {
        let (continuation, timer): (CheckedContinuation<JSONValue, Never>?, Task<Void, Never>?) = lock.withLock {
            guard !done else { return (nil, nil) }
            done = true
            if waiting == nil { early = value }
            let out = (waiting, self.timer)
            waiting = nil
            return out
        }
        timer?.cancel()
        continuation?.resume(returning: value)
        return continuation != nil
    }
}
