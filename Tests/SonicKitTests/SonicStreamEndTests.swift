// How a stream is ended. `sessionEnd` does not end it on the service's side:
// the service finishes what it was generating and then sends `completionEnd`.
// A socket closed before that is counted there as a stream that failed, so
// the client reads on to `completionEnd` before it closes.
import Foundation
import Testing
@testable import SonicKit

@Suite(.timeLimit(.minutes(1))) struct SonicStreamEndTests {
    private func seconds(_ work: () async -> Void) async -> Double {
        let started = ProcessInfo.processInfo.systemUptime
        await work()
        return ProcessInfo.processInfo.systemUptime - started
    }

    private func saidTheEnd(_ socket: StubSocket) async -> Bool {
        await until { socket.kinds().last == "sessionEnd" }
    }

    @Test func theSocketStaysOpenUntilTheServiceSaysCompletionEnd() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.endWait = 5 })
        let stopping = Task { await rig.finish() }
        #expect(await saidTheEnd(socket))
        // The service is still finishing: other events are not the end.
        socket.push("audioOutput", ["content": "AAAA"])
        socket.push("contentEnd", ["stopReason": "END_TURN"])
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(!socket.closed)
        let after = await seconds {
            socket.push("completionEnd")
            await stopping.value
        }
        #expect(socket.endedPolitely() && after < 1)
    }

    @Test func aServiceThatNeverSaysItIsClosedOnAfterTheWait() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.endWait = 0.3 })
        let took = await seconds { await rig.finish() }
        #expect(socket.endedPolitely() && took >= 0.3 && took < 2)
    }

    @Test func aStreamTheServiceClosesItselfIsNotWaitedOn() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.endWait = 5 })
        let stopping = Task { await rig.finish() }
        #expect(await saidTheEnd(socket))
        let after = await seconds {
            socket.drop()
            await stopping.value
        }
        #expect(after < 1)
    }

    @Test func aStreamThatCouldNotBeToldTheEndIsNotWaitedOn() async throws {
        // The socket is gone: the end events cannot be sent, so no completionEnd will come.
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.endWait = 5 })
        socket.dieSilently()
        let took = await seconds { await rig.finish() }
        #expect(socket.closed && took < 2)
    }

    @Test func aReaderStillWaitingOnTheSocketIsToldWhenAnotherTakesOver() async throws {
        // The stream's own reader waits on the socket when the stream is ended. Left hanging, it
        // would hold stop() up; it is told instead, and the frames go to whoever ends the stream.
        let inbox = SocketInbox()
        let outcome = Outcome()
        Task {
            do {
                _ = try await inbox.next(timeout: nil)
                outcome.set("read")
            } catch is ReaderReplaced {
                outcome.set("replaced")
            } catch {
                outcome.set("other")
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        let second = Task { try await inbox.next(timeout: 2) }
        // Nothing here waits on the first reader itself: if it is left hanging, the test must fail, not hang.
        #expect(await until(1) { outcome.value != nil })
        inbox.push(Data([7]))
        let got = try await second.value
        #expect(got == Data([7]) && outcome.value == "replaced")
    }

    @Test func anOldStreamIsReadToItsEndWhenANewOneTakesOver() async throws {
        // Renewal: the old stream's reader is waiting on its socket when the old stream is ended.
        let first = StubSocket(), second = StubSocket()
        let rig = try await Rig.start([first, second], internals: { $0.endWait = 5 })
        guard let old = await rig.core.link else { return }
        await rig.core.renew(old, force: true)
        #expect(await saidTheEnd(first))
        #expect(!first.closed)
        first.push("completionEnd")
        #expect(await until { first.closed })
        let stopping = Task { await rig.finish() }
        #expect(await saidTheEnd(second))
        let took = await seconds { second.push("completionEnd"); await stopping.value }
        #expect(took < 1 && second.endedPolitely())
    }

    @Test func anEndAnsweredBeforeItIsReadForIsStillHeard() async throws {
        // Renewal again, with a service that answers at once. Its `completionEnd` arrives while the
        // old stream's own reader is still the one waiting on the socket: that reader drops what an
        // old stream says, and the one ending the stream then waited the whole five seconds for an
        // answer that had already come.
        let first = StubSocket(), second = StubSocket()
        first.answerTheEndAtOnce()
        let rig = try await Rig.start([first, second], internals: { $0.endWait = 5 })
        guard let old = await rig.core.link else { return }
        await rig.core.renew(old, force: true)
        #expect(await saidTheEnd(first))
        #expect(await until(1.5) { first.closed })
        second.answerTheEndAtOnce()
        let took = await seconds { await rig.finish() }
        #expect(took < 1 && second.endedPolitely())
    }

    @Test func theWaitForTheEndOutlastsTheStreamsOwnReaderTakingTheSocketOnce() async {
        // The stream's own reader was in the middle of a frame when the stream was ended. It comes back
        // for one more read and takes the socket from the one waiting for the end. That is not the socket
        // closing: closing it then would end the stream before the service had finished.
        let socket = StubSocket()
        let signer = EventSigner(credentials: exampleCredentials, region: "us-east-1", service: "bedrock", seed: String(repeating: "0", count: 64))
        let link = SonicLink(socket: socket, signer: signer, openedAt: 0, sendTimeout: 1)
        let waiting = Task { await SonicCore.untilCompletionEnd(link, within: 3) }
        try? await Task.sleep(nanoseconds: 60_000_000)
        _ = try? await socket.receive(timeout: 0.05)  // the stream's own reader, once
        #expect(!link.completed)
        socket.push("completionEnd")
        let took = await seconds { await waiting.value }
        #expect(link.completed && took < 1)
    }

    @Test func aStreamThatHasAlreadySaidCompletionEndIsNotWaitedOnAgain() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.endWait = 5 })
        socket.push("completionEnd")
        #expect(await until { await rig.core.link?.completed == true })
        let took = await seconds { await rig.finish() }
        #expect(socket.endedPolitely() && took < 2)
    }
}

private final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var text: String?
    var value: String? { lock.withLock { text } }
    func set(_ new: String) { lock.withLock { text = new } }
}
