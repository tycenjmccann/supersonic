// Notes: what the app sends on its own. Measured on Nova 2.5 Sonic: text that
// arrives while the model talks cuts its reply like a barge-in. So a note
// waits for a quiet moment; what the user typed goes out at once.
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

private let note = "[SuperSonic note] The download has finished."

/// No renewal in the way.
private func still(_ options: inout NovaSonicOptions) {
    options.renewAfter = never
    options.renewBy = never
    options.quietAfter = never
    options.quietBy = never
}

/// What went to the stream after its first `count` events, the silence for a quiet microphone aside.
private func since(_ socket: StubSocket, _ count: Int) -> [(kind: String, body: JSONValue)] {
    socket.events().dropFirst(count).filter { $0.kind != "audioInput" }
}

@Suite(.timeLimit(.minutes(1))) struct SonicNoteTests {
    @Test(arguments: ["the model is speaking", "its voice is still playing", "the user is speaking", "a reply is owed", "a tool is running"])
    func aNoteWaitsForAQuietMoment(busy: String) async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock, options: still)
        switch busy {
        case "the model is speaking":  // two seconds of its reply have arrived; the turn is not complete
            twoSecondsOfVoice(socket)
            await rig.seen.saw("audio")
        case "its voice is still playing":  // the reply is complete on the wire; its audio has yet to play
            twoSecondsOfVoice(socket)
            endOfVoice(socket)
            await rig.seen.saw("turn")
        case "the user is speaking":
            socket.push("userSpeechStart")
            await rig.seen.saw("speaking")
        case "a reply is owed":  // the user has just finished; the answer has not started
            userTurn(socket, "what is the weather")
            await rig.seen.saw("heard")
        default:
            toolUse(socket, "tool-1")
            await rig.seen.saw("tool")
        }
        var before = socket.events().count
        await rig.core.sendText(note)
        clock.step(0.3)
        await rig.tick(clock)
        let held = since(socket, before).map(\.kind)
        // The moment passes.
        switch busy {
        case "the model is speaking":
            endOfVoice(socket)
            await rig.seen.saw("turn")
        case "the user is speaking":
            socket.push("userSpeechEnd")
            spokenReply(socket, "It is fifty four degrees.")
            await rig.seen.saw("turn")
        case "a reply is owed":
            spokenReply(socket, "It is fifty four degrees.")
            await rig.seen.saw("turn")
        case "a tool is running":
            await rig.core.sendToolResult(id: "tool-1", name: "act", result: ["ok": true])
            spokenReply(socket, "Done.")
            await rig.seen.saw("turn")
        default: break
        }
        before = socket.events().count
        clock.step(2.1)  // 2.4 s after two seconds of voice arrived: not quite played out (half a second of margin)
        await rig.tick(clock)
        let early = busy.contains("speaking") && busy.contains("model") || busy.contains("playing") ? since(socket, before).map(\.kind) : []
        clock.step(0.2)
        await rig.tick(clock)
        let sent = since(socket, before)
        let history = await rig.core.history()
        await rig.finish()

        #expect(held.isEmpty && early.isEmpty)  // nothing goes to the stream while it would cut someone off
        #expect(sent.map(\.kind) == ["contentStart", "textInput", "contentEnd"])  // then it goes, the way typed text does
        #expect(sent.first?.body["role"] == "USER" && sent.first?.body["interactive"] == true)
        #expect(sent.count > 1 && sent[1].body["content"] == .string(note))
        #expect(history.last == Turn("USER", note) && rig.seen.errors.isEmpty)
    }

    @Test func aNoteGoesOutAtOnceWhenNobodyIsTalkingAndTypedTextAlwaysDoes() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock, options: still)
        await rig.core.sendText(note)  // a quiet moment: no tick is needed
        let idle = Array(socket.texts().dropFirst())
        spokenReply(socket, "Your download is done.")
        await rig.seen.saw("turn")
        clock.step(5)
        twoSecondsOfVoice(socket)  // now the model is in the middle of a reply
        await rig.seen.saw("audio", 2)
        await rig.core.sendText("stop, open the other one")  // the user typed this: it may interrupt, as speech would
        await rig.core.sendText(note)
        let busy = Array(socket.texts().dropFirst())
        await rig.finish()
        #expect(idle == [note])
        #expect(busy == [note, "stop, open the other one"])  // the typed text went straight out; the second note is held
    }

    @Test func notesGoOutInTheOrderTheyCameOneAnswerAtATime() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock, options: still)
        twoSecondsOfVoice(socket)
        await rig.seen.saw("audio")
        await rig.core.sendText("[SuperSonic note] first")
        // A late result is a note too.
        await rig.core.sendToolResult(id: "tool-from-an-older-stream", name: "act", result: ["ok": true, "done": ["pressed"]])
        await rig.core.sendText("[SuperSonic note] third")
        endOfVoice(socket)
        await rig.seen.saw("turn")
        var seenAfter: [Int] = []
        func tick(_ seconds: Double) async {
            clock.step(seconds)
            await rig.tick(clock)
            seenAfter.append(socket.texts().count - 1)
        }
        await tick(1.0)  // 0: the voice is still playing
        await tick(2.0)  // 1: quiet, the first goes
        await tick(0.1)  // 1: its answer is owed
        spokenReply(socket, "First is done.", id: "b")
        await rig.seen.saw("turn", 2)
        await tick(1.0)  // 2
        await tick(0.1)  // 2
        spokenReply(socket, "It pressed it.", id: "c")
        await rig.seen.saw("turn", 3)
        await tick(1.0)  // 3
        let texts = Array(socket.texts().dropFirst())
        let history = await rig.core.history()
        await rig.finish()

        #expect(seenAfter == [0, 1, 1, 2, 2, 3])
        #expect(texts.count == 3 && texts[0] == "[SuperSonic note] first" && texts[2] == "[SuperSonic note] third")
        #expect(texts[1].hasPrefix("[SuperSonic note] The act tool you started") && texts[1].hasSuffix(#"<<<{"done":["pressed"],"ok":true}>>>"#))
        // A tool's output is told once and not replayed to later streams; the app's own notes are.
        #expect(history.filter { $0.role == "USER" }.map(\.text) == ["[SuperSonic note] first", "[SuperSonic note] third"])
        #expect(!history.contains { $0.text.contains("<<<") })
    }

    @Test func aNoteThatFindsNoQuietMomentGoesOutAfterThirtySeconds() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock, options: still)
        socket.push("userSpeechStart")  // and the user never stops
        await rig.seen.saw("speaking")
        await rig.core.sendText(note)
        clock.step(29.9)
        await rig.tick(clock)
        let before = Array(socket.texts().dropFirst())
        clock.step(0.2)
        await rig.tick(clock)
        let after = Array(socket.texts().dropFirst())
        await rig.finish()
        #expect(before.isEmpty && after == [note])
    }

    @Test func aNoteDoesNotSlipOutAfterWaitingBehindARenewal() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock, options: still)
        let core = rig.core
        await core.swap.lock()  // a renewal is in progress (it takes about 0.4 s live)
        let sending = Task { await core.sendText(note) }  // quiet right now, so it goes for the stream, and has to wait
        try await Task.sleep(nanoseconds: 20_000_000)
        socket.push("userSpeechStart")  // meanwhile the user starts to talk
        await rig.seen.saw("speaking")
        core.swap.unlock()
        await sending.value
        let slipped = socket.texts().contains(note)
        socket.push("userSpeechEnd")
        spokenReply(socket, "Sure.")
        await rig.seen.saw("turn")
        clock.step(1)
        await rig.tick(clock)
        let later = socket.texts().contains(note)
        await rig.finish()
        #expect(!slipped && later)
    }

    @Test func aDeliveredNoteRestartsTheNoSpeechClock() async throws {
        let clock = TestClock()
        let (first, second) = (StubSocket(), StubSocket())
        // 270 s without speech or text renews the stream.
        let rig = try await Rig.start([first, second], clock: clock) {
            $0.renewAfter = never
            $0.renewBy = never
        }
        clock.step(200)
        await rig.core.sendText(note)  // the service counts it as text, so the 295 s start again
        spokenReply(first, "Your download is done.")
        await rig.seen.saw("turn")
        clock.step(100)
        await rig.tick(clock)
        let at300 = rig.dialer.urls.count
        clock.step(171)
        await rig.tick(clock)
        let at471 = rig.dialer.urls.count
        await rig.finish()
        #expect(at300 == 1 && at471 == 2)
    }

    @Test(arguments: ["forced renewal", "drop", "about to be renewed", "dies as the note is sent"])
    func aHeldNoteIsNotLostWhenTheStreamIsReplaced(how: String) async throws {
        let clock = TestClock()
        let (first, second) = (StubSocket(), StubSocket())
        let rig = try await Rig.start([first, second], clock: clock) {
            $0.renewAfter = never
            $0.renewBy = 100
            $0.quietAfter = never
            $0.quietBy = never
        }
        switch how {
        case "about to be renewed":  // quiet, but 5 s from the hard limit: the answer would be lost with the stream
            clock.step(95)
        case "dies as the note is sent":  // a quiet moment, so it is sent at once, into a socket that has just gone
            first.dieSilently()
        default:
            twoSecondsOfVoice(first)  // the model is talking
            await rig.seen.saw("audio")
        }
        await rig.core.sendText(note)
        await rig.tick(clock)
        let onFirst = first.texts().contains(note)
        if how == "drop" { first.drop() }
        if how == "drop" || how == "dies as the note is sent" {
            await rig.switched(to: second)
            clock.step(3)
        } else {
            clock.step(how == "forced renewal" ? 101 : 6)
        }
        await rig.tick(clock)
        let swapped = await rig.uses(second)
        await rig.finish()
        #expect(!onFirst && !first.texts().contains(note) && swapped)  // it never went to the stream that was on its way out
        #expect(second.history().isEmpty && Array(second.texts().dropFirst()) == [note])  // the next stream gets it once, as a note, not as history
    }
}
