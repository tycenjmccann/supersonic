// Recovery: a stream that drops is replaced without the app seeing more
// than a notice, unless the service keeps saying no or the network stays away.
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

@Suite(.timeLimit(.minutes(1))) struct SonicRecoveryTests {
    @Test func aDroppedStreamIsReplacedWithoutAClosedEvent() async throws {
        let (first, second) = (StubSocket(), StubSocket())
        let gate = Counter()
        let rig = Rig.make([first, second])
        rig.dialer.beforeRedial = {  // the second dial waits, so there is a gap without a stream
            _ = await until { gate.value > 0 }
        }
        let core = rig.core
        try await core.start(system: testSystem, tools: testTools)
        userTurn(first, "open the second result")
        await rig.seen.saw("heard")
        first.drop()
        let gap = await until { await core.link == nil }
        let said = Data((0..<960).map { $0 % 2 == 0 ? 0x00 : 0x30 })
        await core.sendAudio(said)  // spoken while there is no stream
        let text = Task { await core.sendText("still there?") }  // waits for the new stream
        try await Task.sleep(nanoseconds: 50_000_000)
        let waiting = second.texts().isEmpty && rig.dialer.urls.count == 2
        _ = gate.next()
        await rig.switched(to: second)
        await text.value
        let reconnects = await core.reconnects
        await rig.finish()

        #expect(gap && reconnects == 1 && rig.seen.errors.isEmpty)
        #expect(rig.seen.tags().filter { $0 == "closed" }.count == 1 && rig.seen.tags().last == "closed")
        #expect(rig.seen.notices == [SonicNotice.reconnecting, SonicNotice.reconnected])
        #expect(first.closed && second.history() == [Turn("USER", "open the second result")])
        #expect(second.audio().contains(said))  // what was said in the gap was kept and sent
        #expect(waiting && second.texts().last == "still there?")
    }

    @Test func onlyTheLastTwoSecondsSaidInTheGapAreKept() async throws {
        let first = StubSocket()
        let rig = try await Rig.start([first, SonicDialError.unreachable, SonicDialError.unreachable, SonicDialError.unreachable])
        first.drop()
        await rig.seen.saw("closed")  // every retry failed: there is no stream any more
        let rig2 = Rig.make([StubSocket()])
        for index in 0..<100 { await rig2.core.sendAudio(Data(repeating: UInt8(index), count: 1920)) }  // 4 s before any stream
        let kept = await rig2.core.backlog
        #expect(kept.count == 50 && kept.first == Data(repeating: 50, count: 1920))  // 2 s, the newest
        await rig.core.sendAudio(speech)  // and nothing piles up in a session that is over
        let after = await rig.core.backlog
        #expect(after.isEmpty)
        await rig.finish()
        await rig2.finish()
    }

    @Test func aToolResultSurvivesAStreamThatDiesUnderIt() async throws {
        let (first, second) = (StubSocket(), StubSocket())
        let rig = try await Rig.start([first, second])
        toolUse(first, "tool-7")
        await rig.seen.saw("tool")
        first.dieSilently()  // gone, and the reader has not noticed yet
        await rig.core.sendToolResult(id: "tool-7", name: "act", result: ["ok": true, "done": ["clicked"]])
        let onSecond = await rig.uses(second)
        let notes = second.texts().filter { $0.hasPrefix("[SuperSonic note] The act tool") }
        let reconnects = await rig.core.reconnects
        await rig.finish()
        #expect(onSecond && reconnects == 1 && rig.seen.errors.isEmpty && rig.seen.tags().filter { $0 == "closed" }.count == 1)
        #expect(notes.count == 1 && notes.first?.contains(#""clicked""#) == true)
    }

    @Test func aSocketThatStopsTakingDataIsReplaced() async throws {
        let (first, second) = (StubSocket(), StubSocket())
        let rig = try await Rig.start([first, second], internals: { $0.sendTimeout = 0.05 })
        first.stall()  // no pings exist to notice this; only a send that never returns
        let core = rig.core
        let stuck = Task { await core.sendAudio(speech) }
        let moved = await until(3) { await rig.uses(second) }  // within moments, not after the socket's own minutes
        if moved { await core.sendAudio(speech) }
        let reconnects = await core.reconnects
        stuck.cancel()
        await rig.finish()
        #expect(moved && second.audio().contains(speech) && reconnects == 1 && rig.seen.plain() == ["closed"])
    }

    @Test func aStreamThatLostAFrameSendsNothingMore() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.sendTimeout = 0.05 })
        let link = try #require(await rig.core.link)
        let before = socket.sendCalls
        socket.stall()
        for _ in 0..<2 {
            // The send gives up by itself; the wait here is only so that a send which never does fails this test instead of hanging it.
            await #expect(throws: SocketClosed.self) {
                try await withDeadline(3) { try await link.send(SonicWire.event("audioInput", [:])) }
            }
        }
        // The frame that timed out was signed: without it the chain is broken
        // and the service refuses whatever follows, so nothing more is
        // written to that socket.
        #expect(socket.sendCalls - before == 1)
        await rig.finish()
    }

    @Test func framesGoOutInTheOrderTheyWereSignedHoweverManySendAtOnce() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        let link = try #require(await rig.core.link)
        let setup = socket.envelopes().count
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask { try? await link.send(SonicWire.event("textInput", ["content": .string("\(index)")])) }
            }
        }
        // The chain still verifies end to end: each signature covers the one sent before it.
        var prior = rig.dialer.urls[0].components(separatedBy: "X-Amz-Signature=").last ?? ""
        let envelopes = socket.envelopes()
        #expect(envelopes.count == setup + 40)
        for envelope in envelopes {
            let milliseconds = try #require(envelope.headers[":date"]?.number)
            var header = Data([5])
            header.append(Data(":date".utf8))
            header.append(8)
            header.append(bigEndian: milliseconds)
            prior = EventSigner.signature(
                credentials: exampleCredentials, region: "us-east-1", service: "bedrock", prior: prior, headers: header,
                payload: envelope.payload, unixSeconds: milliseconds / 1000)
            #expect(envelope.headers[":chunk-signature"]?.data?.hex == prior)
        }
        await rig.finish()
    }

    @Test func serviceLimitsReconnectQuietly() async throws {
        let limits = [
            ("ModelTimeoutException", "Model has timed out in processing the request. Try your request again."),  // the 8-minute cap
            ("ValidationException", "Timed out waiting for audio bytes or interactive content. Please ensure gaps are less than 295 seconds."),
            ("ModelStreamErrorException", "The system encountered an unexpected error during processing."),
        ]
        for (kind, message) in limits {
            let (first, second) = (StubSocket(), StubSocket())
            let rig = try await Rig.start([first, second])
            first.push(frame: exceptionFrame(kind, message))
            await rig.switched(to: second)
            let reconnects = await rig.core.reconnects
            await rig.finish()
            #expect(rig.seen.plain() == ["closed"] && reconnects == 1, "\(kind)")
        }
    }

    @Test func aNetworkThatGoesAwayIsRetriedWithTheWaitsAsked() async throws {
        let delays = [0.011, 0.012, 0.013, 0.014]
        let slept = Sleeps()
        func patient(_ internals: inout SonicInternals) {
            internals.recoverDelays = delays
            internals.sleep = { slept.add($0) }
        }
        // Wi-Fi drops for a moment: two lookups fail, the third dial works.
        let (first, second) = (StubSocket(), StubSocket())
        let blip = try await Rig.start([first, SonicDialError.unknownHost, SonicDialError.unknownHost, second], internals: patient)
        first.drop()
        await blip.switched(to: second)
        await blip.finish()
        #expect(blip.seen.plain() == ["closed"] && blip.dialer.urls.count == 4)  // no error, no early `closed`
        #expect(slept.all == [0.011, 0.012, 0.013])  // it waited between the tries, as told

        // The network stays away for every try.
        let only = StubSocket()
        let gone = try await Rig.start([only] + Array(repeating: SonicDialError.unknownHost as Any, count: delays.count), internals: patient)
        only.drop()
        await gone.seen.saw("closed")
        await gone.core.stop()
        let reason = "Cannot reach \(testHost). Check the network connection, then start again."
        #expect(gone.seen.got.suffix(2) == [.error(reason), .closed(reason)])  // the reason, in plain words, twice over
        #expect(gone.seen.tags().filter { $0 == "closed" }.count == 1 && gone.dialer.urls.count == 1 + delays.count)
        // By default it keeps trying long enough for a laptop to wake up.
        #expect(SonicInternals().recoverDelays.reduce(0, +) >= 20)
    }

    @Test func aRefusalAtTheStartIsThrownInPlainWords() async throws {
        func refused(_ region: String, _ error: SonicDialError) async -> SonicError? {
            let rig = Rig.make([error], region: region)
            do {
                try await rig.core.start(system: testSystem, tools: testTools)
                return nil
            } catch {
                return error as? SonicError
            }
        }
        let offline = await refused("us-east-1", .unknownHost)
        #expect(offline?.action == .retry && offline?.description.contains("Check the network") == true)
        let typo = await refused("us-esat-1", .unknownHost)
        #expect(typo?.description.hasPrefix("Cannot reach bedrock-runtime.us-esat-1.amazonaws.com.") == true)
        let missing = await refused("eu-west-3", .status(404))
        #expect(missing?.description.contains("not available in the Region eu-west-3") == true)
    }

    @Test func refusedCredentialsAreLookedUpAgainOnceThenExplained() async throws {
        let denied = exceptionFrame("AccessDeniedException", "Invalid security token for request, please fix your input and try again.")
        // Refused twice: the second try is with fresh credentials, then it is explained.
        let sockets = [StubSocket(denied), StubSocket(denied)]
        let twice = Rig.make(sockets, signedIn: false, internals: { $0.firstFrame = 0.5 })
        let counter = Counter()
        twice.aws.cli { _ in
            CLIOutput(status: 0, stdout: #"{"AccessKeyId": "ASIA\#(counter.next())EXAMPLE", "SecretAccessKey": "s"}"#, stderr: "")
        }
        await #expect {
            try await twice.core.start(system: testSystem, tools: testTools)
        } throws: { error in
            "\(error)".contains("bedrock:InvokeModel") && "\(error)".contains("aws sso login")
        }
        #expect(twice.dialer.urls.count == 2 && sockets.allSatisfy(\.closed))
        // The cached keys were dropped: the second dial was signed with keys looked up again.
        #expect(twice.aws.calls.count == 2)
        #expect(twice.dialer.urls.first?.contains("ASIA0EXAMPLE") == true && twice.dialer.urls.last?.contains("ASIA1EXAMPLE") == true)

        // Expired, then fine with fresh keys: the app never hears of it.
        let good = StubSocket()
        let expired = StubSocket(exceptionFrame("ExpiredTokenException", "The security token included in the request is expired"))
        let rig = try await Rig.start([expired, good], internals: { $0.firstFrame = 0.05 })
        let onGood = await rig.uses(good)
        await rig.finish()
        #expect(onGood && rig.seen.tags() == ["closed"])
    }

    @Test func aStreamThatKeepsFailingEndsWithTheReason() async throws {
        // Fatal in the middle of a session: no point dialling again.
        let socket = StubSocket()
        let fatal = try await Rig.start([socket, StubSocket()])
        socket.push(frame: exceptionFrame("ValidationException", "The provided model identifier is invalid."))
        await fatal.seen.saw("closed")
        await fatal.core.sendText("hello")  // nothing to send it on: dropped, without hanging
        await fatal.core.stop()
        #expect(fatal.seen.tags() == ["error", "closed"] && fatal.dialer.urls.count == 1)
        #expect(fatal.seen.errors.first?.contains("does not know the model") == true)

        // The stream drops, and the service says no to the next one.
        func refusedWhileReopening(_ frame: Data) async throws -> (tags: [String], dials: Int, error: String) {
            let first = StubSocket()
            let rig = try await Rig.start([first] + (0..<4).map { _ in StubSocket(frame) as Any })
            await rig.core.wait(forFirstFrame: 0.5)
            first.drop()
            await rig.seen.saw("closed")
            await rig.core.stop()
            return (rig.seen.plain(), rig.dialer.urls.count, rig.seen.errors.first ?? "")
        }
        let unknown = try await refusedWhileReopening(exceptionFrame("ValidationException", "The provided model identifier is invalid."))
        #expect(unknown.tags == ["error", "closed"] && unknown.dials == 2 && unknown.error.contains("does not know the model"))  // no second try
        let denied = try await refusedWhileReopening(exceptionFrame("AccessDeniedException", "Invalid security token for request."))
        // Once more with fresh credentials, then stop.
        #expect(denied.tags == ["error", "closed"] && denied.dials == 3 && denied.error.contains("bedrock:InvokeModel"))

        // Every new stream is closed while it is being set up.
        let sockets = (0..<4).map { _ in StubSocket() }
        for socket in sockets.dropFirst() { socket.drop() }
        let closing = try await Rig.start(sockets)
        sockets[0].drop()
        await closing.seen.saw("closed")
        await closing.core.stop()
        #expect(closing.seen.plain() == ["error", "closed"] && closing.dialer.urls.count == 4 && sockets.allSatisfy(\.closed))  // one try per delay
        #expect(closing.seen.errors == ["Nova Sonic closed the voice stream while it was being set up. Try again in a moment."])
    }

    @Test(arguments: [1.0, 60.0])
    func streamsThatDieYoungEndTheSessionAndOldOnesAreJustReplaced(lifetime: Double) async throws {
        // Every new stream opens, then drops after `lifetime` seconds.
        let clock = TestClock()
        let sockets = (0..<6).map { _ in StubSocket() }
        let rig = try await Rig.start(sockets, clock: clock)
        for socket in sockets.prefix(5) {
            guard await until(1, { await rig.uses(socket) }) else { break }
            clock.step(lifetime)
            socket.drop()
            _ = await until { await !rig.uses(socket) }
        }
        _ = await until {
            let over = await rig.core.dead
            let last = await rig.uses(sockets[5])
            return over || last
        }
        let dead = await rig.core.dead
        await rig.finish()
        if lifetime < 5 {
            // The third short life in a row is the last.
            #expect(dead && rig.seen.plain() == ["error", "closed"] && rig.dialer.urls.count == 3)
            #expect(rig.seen.errors == [SonicText.dropped])
        } else {
            // Drops spread over a long session are just replaced.
            #expect(!dead && rig.seen.plain() == ["closed"] && rig.dialer.urls.count == 6)
        }
    }

    @Test func noSocketIsLeftOpen() async throws {
        // Stopped while the first stream is still being set up.
        let slow = StubSocket()
        let starting = Rig.make([slow], internals: { $0.firstFrame = 30 })
        let core = starting.core
        let start = Task { try await core.start(system: testSystem, tools: testTools) }
        _ = await until { slow.kinds().count >= 6 }
        start.cancel()
        let result = await start.result
        _ = await until { slow.closed }
        await starting.finish()
        #expect(throws: (any Error).self) { try result.get() }
        #expect(slow.endedPolitely())

        // The session is stopped while a dropped stream is being replaced.
        let (first, second) = (StubSocket(), StubSocket())
        let rig = try await Rig.start([first, second])
        await rig.core.wait(forFirstFrame: 30)  // the replacement is slow to answer
        first.drop()
        _ = await until { !second.sent.isEmpty }
        await rig.finish()
        #expect(first.closed && second.endedPolitely())

        // A first frame that cannot be read: said in plain words, not the decoder's.
        var bytes = Data([0, 0, 0, 0x20])
        bytes.append(Data("garbage-garbage-garbage-garbage!".utf8))
        let garbage = StubSocket(bytes)
        let unreadable = Rig.make([garbage], internals: { $0.firstFrame = 0.5 })
        await #expect {
            try await unreadable.core.start(system: testSystem, tools: testTools)
        } throws: { error in
            "\(error)" == "Nova Sonic answered with data that could not be read. Try again in a moment."
        }
        _ = await until { garbage.closed }
        #expect(garbage.closed)
    }
}

/// The waits a recovery asked for.
final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Double] = []

    func add(_ seconds: Double) { lock.withLock { asked.append(seconds) } }
    var all: [Double] { lock.withLock { asked } }
}
