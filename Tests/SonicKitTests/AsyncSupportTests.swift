// The small concurrency tools under the stream: the lock that keeps frames
// in signing order, the deadline for calls that may never return, and the
// inbox that lets a read time out without losing a message.
import Foundation
import Testing

@testable import SonicKit

@Suite(.timeLimit(.minutes(1))) struct AsyncSupportTests {
    @Test func theLockIsHeldAcrossAwaitsAndPassesInTheOrderAsked() async {
        let lock = AsyncLock()
        let order = Sleeps()
        await lock.lock()
        var waiting: [Task<Void, Never>] = []
        for index in 0..<20 {
            waiting.append(
                Task {
                    await lock.lock()
                    order.add(Double(index))
                    try? await Task.sleep(nanoseconds: 1_000_000)  // holds it across an await
                    order.add(Double(index) + 0.5)
                    lock.unlock()
                })
            try? await Task.sleep(nanoseconds: 2_000_000)  // so that they queue in this order
        }
        #expect(order.all.isEmpty)  // nobody got in while it was held
        lock.unlock()
        for task in waiting { await task.value }
        // Each one finished before the next began, in the order they asked.
        var expected: [Double] = []
        for index in 0..<20 { expected += [Double(index), Double(index) + 0.5] }
        #expect(order.all == expected)
    }

    @Test func aDeadlineGivesUpOnWorkThatNeverReturns() async throws {
        #expect(try await withDeadline(1) { 7 } == 7)
        let began = Date()
        await #expect(throws: DeadlineExceeded.self) {
            try await withDeadline(0.05) { try await Task.sleep(nanoseconds: 60_000_000_000) }
        }
        #expect(Date().timeIntervalSince(began) < 2)
        struct Failed: Error {}
        await #expect(throws: Failed.self) { try await withDeadline(1) { throw Failed() } }
    }

    @Test func aCancelledCallerLeavesAtOnceUnlessTheWorkIsShielded() async throws {
        let finished = Counter()
        let plain = Task {
            try await withDeadline(30) {
                try await Task.sleep(nanoseconds: 300_000_000)
                _ = finished.next()
            }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        plain.cancel()
        let began = Date()
        await #expect(throws: CancellationError.self) { try await plain.value }
        #expect(Date().timeIntervalSince(began) < 0.2 && finished.value == 0)

        // Shielded (a signed frame on its way to the socket): the work is finished, cancel or not.
        let sent = Counter()
        let shielded = Task {
            try await withDeadline(30, shielded: true) {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { done.resume() }  // work that ignores cancellation
                }
                _ = sent.next()
            }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        shielded.cancel()
        try await shielded.value
        #expect(sent.value == 1)
    }

    @Test func theInboxHandsMessagesOverInOrderAndATimedOutReadLosesNone() async throws {
        let inbox = SocketInbox()
        inbox.push(Data([1]))
        inbox.push(Data([2]))
        #expect(try await inbox.next(timeout: nil) == Data([1]))
        #expect(try await inbox.next(timeout: 1) == Data([2]))
        // Nothing arrives in time: nil, not an error.
        let began = Date()
        #expect(try await inbox.next(timeout: 0.05) == nil)
        #expect(Date().timeIntervalSince(began) < 1)
        // The message that comes after the reader gave up is still there for the next read.
        inbox.push(Data([3]))
        #expect(try await inbox.next(timeout: 0.05) == Data([3]))
        // A reader that is waiting gets the message the moment it arrives.
        let reader = Task { try await inbox.next(timeout: 5) }
        try await Task.sleep(nanoseconds: 20_000_000)
        inbox.push(Data([4]))
        #expect(try await reader.value == Data([4]))
        // The timer of a read that was answered in time must not end a later read early.
        let answered = Task { try await inbox.next(timeout: 0.15) }
        try await Task.sleep(nanoseconds: 20_000_000)
        inbox.push(Data([5]))
        #expect(try await answered.value == Data([5]))  // its 0.15 s timer is still ticking
        let later = Task { try await inbox.next(timeout: 5) }
        try await Task.sleep(nanoseconds: 300_000_000)  // the old timer has fired by now
        inbox.push(Data([6]))
        #expect(try await later.value == Data([6]))
    }

    @Test func aClosedInboxGivesWhatItHasAndThenFails() async throws {
        let inbox = SocketInbox()
        inbox.push(Data([1]))
        inbox.fail(SocketClosed())
        inbox.push(Data([2]))  // the last frame before the close may still be on its way in
        #expect(try await inbox.next(timeout: nil) == Data([1]))
        #expect(try await inbox.next(timeout: nil) == Data([2]))
        await #expect(throws: SocketClosed.self) { try await inbox.next(timeout: nil) }
        await #expect(throws: SocketClosed.self) { try await inbox.next(timeout: 1) }
        // A reader that was waiting when it closed is told at once.
        let open = SocketInbox()
        let reader = Task { try await open.next(timeout: nil) }
        try await Task.sleep(nanoseconds: 20_000_000)
        open.fail(SocketClosed())
        await #expect(throws: SocketClosed.self) { try await reader.value }
    }

    @Test func aCancelledReadStopsWaitingAndLosesNothing() async throws {
        let inbox = SocketInbox()
        let reader = Task { try await inbox.next(timeout: nil) }
        try await Task.sleep(nanoseconds: 20_000_000)
        reader.cancel()
        await #expect(throws: CancellationError.self) { try await reader.value }
        inbox.push(Data([9]))
        #expect(try await inbox.next(timeout: 1) == Data([9]))
    }
}
