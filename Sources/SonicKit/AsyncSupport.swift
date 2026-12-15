// Two small tools the stream code needs and Swift does not ship: a lock that
// can be held across an `await`, and a deadline for calls that may never return.
import Foundation
import os

/// A lock for async code. Waiters get it in the order they asked, which is
/// what the signature chain of the voice stream depends on: frames must be
/// sent in the order they were signed.
final class AsyncLock: @unchecked Sendable {
    private struct State {
        var held = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func lock() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let free = state.withLock { state -> Bool in
                if state.held {
                    state.waiters.append(waiter)
                    return false
                }
                state.held = true
                return true
            }
            if free { waiter.resume() }
        }
    }

    func unlock() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiters.isEmpty {
                state.held = false
                return nil
            }
            return state.waiters.removeFirst()  // the lock passes straight to the next in line
        }
        next?.resume()
    }
}

struct DeadlineExceeded: Error {}

/// One result, set once, awaited once. The first `finish` wins.
final class OnceGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiter: CheckedContinuation<Value, Error>?

    func finish(_ outcome: Result<Value, Error>) {
        let waiting: CheckedContinuation<Value, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = outcome
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: outcome)
    }

    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
            let ready: Result<Value, Error>? = lock.withLock {
                if result == nil { waiter = continuation }
                return result
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}

/// Run `work`, but give up after `seconds` (throws `DeadlineExceeded`) or,
/// unless `shielded`, when the caller is cancelled. The work is left behind
/// if it does not stop by itself: a socket that takes no data never returns
/// from `send`, and there are no pings on this stream to notice it any other
/// way.
func withDeadline<Value: Sendable>(
    _ seconds: Double, shielded: Bool = false, _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let gate = OnceGate<Value>()
    let worker = Task {
        do { gate.finish(.success(try await work())) } catch { gate.finish(.failure(error)) }
    }
    let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(min(max(seconds, 0), 1e9) * 1e9))
        guard !Task.isCancelled else { return }
        gate.finish(.failure(DeadlineExceeded()))
        worker.cancel()
    }
    defer { timer.cancel() }
    if shielded { return try await gate.wait() }
    return try await withTaskCancellationHandler {
        try await gate.wait()
    } onCancel: {
        gate.finish(.failure(CancellationError()))
        worker.cancel()
    }
}
