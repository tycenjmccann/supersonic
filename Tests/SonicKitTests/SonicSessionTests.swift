// The voice session against a stub socket: what it sends to set a stream up,
// how the service's frames become `VoiceEvent`s, and what happens to frames
// that cannot be read.
import Foundation
import SuperSonicTypes
import Testing

@testable import SonicKit

@Suite(.timeLimit(.minutes(1))) struct SonicSetupTests {
    @Test func startSendsOneSignedSetupInOrder() async throws {
        let socket = StubSocket()
        let rig = Rig.make([socket], voice: "tiffany", options: { $0.silenceMs = 450 })
        try await rig.core.start(system: testSystem, tools: testTools)
        let events = socket.events()
        let envelopes = socket.envelopes()
        await rig.finish()

        let url = try #require(rig.dialer.urls.first)
        #expect(url.hasPrefix("wss://\(testHost)/model/amazon.nova-2-5-sonic/invoke-with-bidirectional-stream-websocket?"))
        #expect(url.contains("X-Amz-Credential=\(exampleKey)%2F") && url.contains("%2Fus-east-1%2Fbedrock%2Faws4_request"))
        #expect(url.contains("X-Amz-Expires=60") && url.contains("X-Amz-SignedHeaders=host"))  // only `host` is signed, short expiry

        try #require(events.prefix(6).map(\.kind) == ["sessionStart", "promptStart", "contentStart", "textInput", "contentEnd", "contentStart"])
        let (sessionStart, prompt, systemStart, systemText, audio) = (events[0].body, events[1].body, events[2].body, events[3].body, events[5].body)
        #expect(sessionStart["turnDetectionConfiguration"] == ["endpointingSensitivity": "MEDIUM"])
        #expect(sessionStart["inferenceConfiguration"]?["maxTokens"] == 1024)
        #expect(prompt["audioOutputConfiguration"]?["sampleRateHertz"] == 24000 && prompt["audioOutputConfiguration"]?["voiceId"] == "tiffany")
        let tools = try #require(prompt["toolConfiguration"]?["tools"]?.array)
        #expect(tools.count == 1 && tools[0]["toolSpec"]?["name"] == "act")
        let schema = try #require(tools[0]["toolSpec"]?["inputSchema"]?["json"]?.string)
        #expect(JSONValue(json: schema) == testTools[0].schema)  // the schema travels as JSON text
        #expect(systemStart["role"] == "SYSTEM" && systemStart["type"] == "TEXT" && systemStart["interactive"] == false)
        #expect(systemText["content"] == .string(testSystem))
        // One SYSTEM block per stream: a second one ends it.
        #expect(events.filter { $0.kind == "contentStart" && $0.body["role"] == "SYSTEM" }.count == 1)
        #expect(audio["type"] == "AUDIO" && audio["role"] == "USER" && audio["interactive"] == true)
        #expect(audio["audioInputConfiguration"]?["sampleRateHertz"] == 24000)
        #expect(Set(events[1..<6].compactMap { $0.body["promptName"]?.string }).count == 1)

        // Every frame is signed, and each signature covers the one before it,
        // starting from the signature of the presigned URL.
        var prior = url.components(separatedBy: "X-Amz-Signature=").last ?? ""
        #expect(envelopes.count == events.count && envelopes.count >= 6)
        for envelope in envelopes {
            let milliseconds = try #require(envelope.headers[":date"]?.number)
            var header = Data([5])
            header.append(Data(":date".utf8))
            header.append(8)
            header.append(bigEndian: milliseconds)
            prior = EventSigner.signature(
                credentials: exampleCredentials, region: "us-east-1", service: "bedrock", prior: prior, headers: header,
                payload: envelope.payload, unixSeconds: milliseconds / 1000)
            #expect(envelope.headers[":chunk-signature"] == .bytes(Data(hex: prior)!))
        }
    }

    @Test func theVoiceIsSentTheWayTheServiceKnowsItAndARefusedOneEndsTheStart() async throws {
        // Ids are lower case on the service; "Tiffany" is refused there.
        let socket = StubSocket()
        let rig = Rig.make([socket], voice: " Tiffany ")
        try await rig.core.start(system: testSystem, tools: [])
        let sent = socket.events()[1].body["audioOutputConfiguration"]?["voiceId"]
        await rig.finish()
        #expect(sent == "tiffany")
        let unnamed = StubSocket()
        let plain = Rig.make([unnamed], voice: "")
        try await plain.core.start(system: testSystem, tools: [])
        #expect(unnamed.events()[1].body["audioOutputConfiguration"]?["voiceId"] == .string(NovaSonicSession.defaultVoice))
        await plain.finish()

        // A voice the service does not know: its first frame says so, and the start fails with the voices it has.
        let refusing = StubSocket(exceptionFrame("ValidationException", "RequestId=abc : Received invalid id: 'bob'. Please check AWS documentation for valid voiceIds."))
        let wrong = Rig.make([refusing, StubSocket()], voice: "bob", internals: { $0.firstFrame = 0.5 })
        await #expect {
            try await wrong.core.start(system: testSystem, tools: [])
        } throws: { error in
            "\(error)".hasPrefix("Nova Sonic has no voice called 'bob'. Choose one of these in the settings: tiffany, matthew,")
        }
        #expect(wrong.dialer.urls.count == 1 && refusing.closed)  // not tried again, and the socket is not left open
    }

    @Test func aSessionWithoutToolsSendsNoToolConfiguration() async throws {
        let socket = StubSocket()
        let rig = Rig.make([socket])
        try await rig.core.start(system: testSystem, tools: [])
        let prompt = socket.events()[1].body
        await rig.finish()
        #expect(prompt["toolConfiguration"] == nil && prompt["toolUseOutputConfiguration"] == nil)
    }

    @Test func onlyAnAPIKeyIsRefusedInPlainWords() async throws {
        let rig = Rig.make([StubSocket()], signedIn: false, internals: { $0.hasAPIKey = { true } })
        await #expect {
            try await rig.core.start(system: testSystem, tools: testTools)
        } throws: { error in
            let text = "\(error)"
            return text.contains("API key cannot open the voice stream") && text.contains("aws configure") && text.contains("aws sso login")
        }
        #expect(rig.dialer.urls.isEmpty)  // nothing was dialled

        // With a real sign-in next to the key, the key is simply not used.
        let signedIn = Rig.make([StubSocket()], internals: { $0.hasAPIKey = { true } })
        try await signedIn.core.start(system: testSystem, tools: testTools)
        await signedIn.finish()
        #expect(signedIn.dialer.urls.first?.contains("X-Amz-Credential=\(exampleKey)%2F") == true)
    }

    @Test func noSignInSaysWhatToRun() async throws {
        let rig = Rig.make([StubSocket()], signedIn: false)
        await #expect {
            try await rig.core.start(system: testSystem, tools: testTools)
        } throws: { error in
            "\(error)".contains("aws sso login") && "\(error)".contains("aws configure") && (error as? SonicError)?.action == .fatal
        }
        #expect(rig.dialer.urls.isEmpty)
    }

    @Test func aSessionStartsOnceAndNotAfterItHasEnded() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        try await rig.core.start(system: "another", tools: [])  // already running: nothing happens
        #expect(rig.dialer.urls.count == 1 && socket.texts() == [testSystem])
        await rig.finish()
        await rig.core.stop()  // stopping twice is fine
        #expect(rig.seen.tags() == ["closed"] && rig.seen.got.last == .closed(nil))  // the app asked: no reason
        await #expect(throws: SonicError.self) { try await rig.core.start(system: testSystem, tools: testTools) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct SonicEventTests {
    @Test func oneTurnMapsToVoiceEvents() async throws {
        let voice = pcm(samples: 480, value: 0x10)
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        socket.push("completionStart", ["completionId": "c"])
        userTurn(socket, "search for jev")
        toolUse(socket, "tool-1")
        spokenReply(socket, "Searching now.", audio: voice)
        socket.push(
            "usageEvent",
            ["details": ["delta": ["input": ["speechTokens": 50, "textTokens": 7], "output": ["speechTokens": 9, "textTokens": 4]]]])
        await rig.seen.saw("usage")
        let kept = await rig.core.memory.turns
        let pending = await rig.core.pending.ids
        await rig.finish()

        #expect(
            rig.seen.got == [
                .userSpeaking(true), .userSpeaking(false),
                .userTranscript("search for jev"),  // finals only: one per utterance
                .toolCall(ToolCall(id: "tool-1", name: "act", arguments: ["lines": ["press enter"]])),
                .assistantText("Searching now."), .audio(voice), .turnComplete,
                .usage(inputTokens: 57, outputTokens: 13), .closed(nil),
            ])
        // The FINAL copy of what was spoken is history, not a second transcript.
        #expect(kept == [Turn("USER", "search for jev"), Turn("ASSISTANT", "Searching now.")])
        #expect(pending == ["tool-1"])
    }

    @Test func bargeInIsInterruptedThenTurnComplete() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock)
        socket.push("contentStart", ["contentId": "a", "type": "AUDIO", "role": "ASSISTANT"])
        socket.push("audioOutput", ["contentId": "a", "content": .string(pcm(samples: 24000).base64EncodedString())])
        await rig.seen.saw("audio")
        clock.step(0.2)
        let talking = await !rig.core.quiet()  // a second of speech has been sent: it is still playing
        socket.push("userSpeechStart")
        socket.push("contentEnd", ["contentId": "a", "type": "AUDIO", "stopReason": "PARTIAL_TURN"])
        socket.push("contentStart", ["contentId": "i", "type": "TEXT", "role": "ASSISTANT", "additionalModelFields": #"{"generationStage":"FINAL"}"#])
        socket.push("textOutput", ["contentId": "i", "role": "ASSISTANT", "content": #"{ "interrupted" : true }"#])
        socket.push("contentEnd", ["contentId": "i", "type": "TEXT", "stopReason": "INTERRUPTED"])
        socket.push("contentStart", ["contentId": "f", "type": "TEXT", "role": "ASSISTANT", "additionalModelFields": #"{"generationStage":"FINAL"}"#])
        socket.push("textOutput", ["contentId": "f", "role": "ASSISTANT", "content": "It is fifty four degrees."])
        socket.push("contentEnd", ["contentId": "f", "type": "TEXT", "stopReason": "PARTIAL_TURN"])
        socket.push("userSpeechEnd")
        await rig.seen.saw("silent")
        clock.step(0.2)
        let speakUntil = await rig.core.speakUntil
        let kept = await rig.core.memory.turns
        await rig.finish()

        #expect(rig.seen.tags() == ["audio", "speaking", "interrupted", "turn", "silent", "closed"])
        #expect(talking && speakUntil <= clock.t)  // what was not played is dropped: nothing is "still playing"
        #expect(kept == [Turn("ASSISTANT", "It is fifty four degrees.")])  // the marker is not speech
    }

    @Test func toolResultAndTypedTextFrames() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        socket.push("toolUse", ["toolName": "act", "toolUseId": "tool-9", "content": "not json"])
        await rig.seen.saw("tool")
        let before = socket.events().count
        await rig.core.sendToolResult(id: "tool-9", name: "act", result: ["ok": true, "done": ["ok"]])
        await rig.core.sendText("and then press enter")  // typed by the user while the answer is on its way
        let sent = Array(socket.events()[before...])
        let pending = await rig.core.pending.ids
        let history = await rig.core.history()
        await rig.finish()

        // Bad arguments reach the agent, which answers the model.
        #expect(rig.seen.got.first == .toolCall(ToolCall(id: "tool-9", name: "act", arguments: ["_raw": "not json"])))
        try #require(sent.map(\.kind) == ["contentStart", "toolResult", "contentEnd", "contentStart", "textInput", "contentEnd"])
        let (start, result, end, textStart, text) = (sent[0].body, sent[1].body, sent[2].body, sent[3].body, sent[4].body)
        #expect(start["type"] == "TOOL" && start["role"] == "TOOL" && start["interactive"] == false)
        #expect(start["toolResultInputConfiguration"]?["toolUseId"] == "tool-9")
        #expect(JSONValue(json: result["content"]?.string ?? "") == ["ok": true, "done": ["ok"]])
        #expect(result["contentName"] == start["contentName"] && end["contentName"] == start["contentName"])
        // What the user typed goes out at once, as an interactive USER block: the model answers it aloud.
        #expect(textStart["type"] == "TEXT" && textStart["role"] == "USER" && textStart["interactive"] == true)
        #expect(text["content"] == "and then press enter")
        #expect(pending.isEmpty)  // the call is answered
        #expect(history == [Turn("USER", "and then press enter")])
    }

    @Test func aFrameThatCannotBeReadIsSkippedAndCounted() async throws {
        let malformed: [(String, Data)] = [
            ("event is a list", oddFrame(#"{"event": [5]}"#)),
            ("event body is a number", oddFrame(#"{"event": {"audioOutput": 7}}"#)),
            ("audio that is not base64", oddFrame(#"{"event": {"audioOutput": {"content": "!!!notbase64"}}}"#)),
            ("audio that is a number", oddFrame(#"{"event": {"audioOutput": {"content": 7}}}"#)),
            ("audio without content", oddFrame(#"{"event": {"audioOutput": {}}}"#)),
            ("text that is a list", oddFrame(#"{"event": {"textOutput": {"role": "USER", "content": ["x"]}}}"#)),
            ("tool call without an id", oddFrame(#"{"event": {"toolUse": {"toolName": "act", "content": "{}"}}}"#)),
            ("not json at all", EventStream.encode(headers: SonicWire.innerHeaders, payload: Data("not json".utf8))),
        ]
        for (name, frame) in malformed {
            let socket = StubSocket()
            let rig = try await Rig.start([socket, StubSocket()])
            socket.push(frame: frame)
            userTurn(socket, "still there")  // healthy frames right after it
            await rig.seen.saw("heard")
            let counted = await rig.core.malformed
            let same = await rig.uses(socket)
            await rig.finish()
            #expect(counted == 1 && rig.dialer.urls.count == 1 && same, "\(name)")  // counted once, same stream, no reconnect
            #expect(rig.seen.tags() == ["speaking", "silent", "heard", "closed"], "\(name)")  // and the reader went on
        }
    }

    @Test func oddButReadableFramesStillCount() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        // Fields the service sends as JSON text, arriving as objects instead.
        socket.push(
            "contentStart", ["contentId": "s", "type": "TEXT", "role": "ASSISTANT", "additionalModelFields": ["generationStage": "SPECULATIVE"]])
        socket.push("textOutput", ["contentId": "s", "role": "ASSISTANT", "content": "On it."])
        socket.push("toolUse", ["toolUseId": "t", "toolName": "act", "content": ["lines": ["press enter"]]])
        socket.push("usageEvent", ["details": ["delta": ["input": [1]]]])
        await rig.seen.saw("usage")
        let counted = await rig.core.malformed
        await rig.finish()
        #expect(counted == 0)
        #expect(
            rig.seen.got == [
                .assistantText("On it."), .toolCall(ToolCall(id: "t", name: "act", arguments: ["lines": ["press enter"]])),
                .usage(inputTokens: 0, outputTokens: 0), .closed(nil),
            ])
    }

    @Test func aReaderThatFailsEndsInANewStream() async throws {
        // Bytes that are no event stream, and a socket that fails in a way nobody planned for.
        struct Unplanned: Error {}
        for garbage in [true, false] {
            let (first, second) = (StubSocket(), StubSocket())
            let rig = try await Rig.start([first, second])
            if garbage {
                var bytes = Data([0, 0, 0, 0x20])
                bytes.append(Data("garbage-garbage-garbage-garbage!".utf8))
                first.push(frame: bytes)
            } else {
                first.fail(Unplanned())
            }
            await rig.switched(to: second)
            userTurn(second, "hello again")
            await rig.seen.saw("heard")
            await rig.finish()
            #expect(rig.seen.plain() == ["speaking", "silent", "heard", "closed"], "garbage: \(garbage)")
            #expect(rig.seen.notices == [SonicNotice.reconnecting, SonicNotice.reconnected])  // a notice, never `closed`
        }
    }
}

@Suite(.timeLimit(.minutes(1))) struct SonicAudioTests {
    @Test func microphoneAudioGoesThroughUntouchedAndInOrder() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket])
        let chunks = (0..<5).map { index in Data(repeating: UInt8(index + 1), count: 1920) }
        for chunk in chunks { await rig.core.sendAudio(chunk) }
        await rig.core.sendAudio(Data())  // nothing: nothing is sent
        let audio = socket.audio()
        let frames = socket.events().filter { $0.kind == "audioInput" }
        let link = await rig.core.link
        await rig.finish()
        #expect(audio == chunks)
        // Continuous frames of the one audio block opened at setup.
        #expect(frames.allSatisfy { $0.body["contentName"]?.string == link?.audio && $0.body["promptName"]?.string == link?.prompt })
    }

    @Test func silenceGoesOutOnlyWhenTheMicrophoneIsReallyQuiet() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let rig = try await Rig.start([socket], clock: clock)

        // 1. The user talks: a 40 ms chunk every 40 ms, a tick every 80 ms.
        for index in 0..<10 {
            clock.step(0.04)
            await rig.core.sendAudio(speech)
            if index % 2 == 1 { await rig.tick(clock) }
        }
        let whileTalking = socket.silenceSeconds()
        // 2. The process stalls 350 ms mid-sentence. The overdue tick runs first, then the queued speech arrives.
        clock.step(0.35)
        await rig.tick(clock, late: 0.25)
        for _ in 0..<8 { await rig.core.sendAudio(speech) }
        clock.step(0.1)
        await rig.tick(clock)
        let afterStall = socket.silenceSeconds()
        // 3. A slow uplink: the next chunk takes a while to leave. Two ticks pass meanwhile.
        socket.gate(true)
        let core = rig.core
        let slow = Task { await core.sendAudio(speech) }
        _ = await until { await core.micSends == 1 }
        for _ in 0..<2 {
            clock.step(0.3)
            await rig.tick(clock)
        }
        socket.gate(false)
        await slow.value
        clock.step(0.1)
        await rig.tick(clock)
        let slowSocket = socket.silenceSeconds()
        // 4. Now the microphone really stops. After the gap, silence covers exactly the time that passes.
        let stoppedAt = clock.t - 0.1
        for _ in 0..<10 {
            clock.step(0.1)
            await rig.tick(clock)
        }
        let quiet = socket.silenceSeconds()
        let elapsed = clock.t - stoppedAt
        let spoken = socket.audio().filter { $0 == speech }.count
        await rig.finish()

        #expect(whileTalking == 0 && afterStall == 0 && slowSocket == 0)  // never inside speech
        #expect(spoken == 19)  // and every chunk of speech arrived
        #expect(abs(quiet - elapsed) < 0.001)  // a turn can end: the stream hears real-time silence
    }

    @Test func aChunkWaitingInTheQueueCountsAsAudioOnItsWayOut() async throws {
        let clock = TestClock()
        let socket = StubSocket()
        let meter = MicMeter()
        let aws = FakeAWS()
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        var internals = SonicInternals()
        internals.connector = { _ in socket }
        internals.tick = nil
        internals.firstFrame = 0.01
        internals.resolver = aws.resolver()
        internals.clock = { clock.t }
        let core = SonicCore(settings: AWSSettings(), voice: "matthew", model: "", internals: internals, meter: meter)
        try await core.start(system: testSystem, tools: [])
        meter.add()  // the app has handed a chunk over; it has not reached the socket yet
        clock.step(5)
        await core.tick(clock.t)
        let held = socket.silenceSeconds()
        meter.done()
        clock.step(0.3)
        await core.tick(clock.t)
        let filled = socket.silenceSeconds()
        await core.stop()
        #expect(held == 0 && filled > 0)
    }

    @Test func theKeeperFillsSilenceByItselfAndStopsWithTheSession() async throws {
        let socket = StubSocket()
        let rig = try await Rig.start([socket], internals: { $0.tick = 0.02 })
        let filling = await until { socket.silenceSeconds() >= 0.2 }  // nobody sends audio: the keeper does
        let keeper = await rig.core.keeper
        await rig.finish()
        let after = socket.audio().count
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(filling && keeper != nil)
        #expect(socket.audio().count == after)  // stop() leaves no keeper behind
        let left = await (rig.core.tasks.count, rig.core.closers.count)
        #expect(left == (0, 0))  // nothing of it is still running
        #expect(socket.endedPolitely() && rig.seen.tags() == ["closed"])
    }

    @Test func theSessionObjectQueuesMicrophoneAudioWithoutBlockingAndKeepsItsOrder() async throws {
        let socket = StubSocket()
        let aws = FakeAWS()
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
        var internals = SonicInternals()
        internals.connector = { _ in socket }
        internals.tick = nil
        internals.firstFrame = 0.01
        internals.resolver = aws.resolver()
        let session = NovaSonicSession(
            settings: AWSSettings(), voice: NovaSonicSession.defaultVoice, model: NovaSonicSession.defaultModel,
            options: NovaSonicOptions(), internals: internals)
        let seen = Collector(session.events)
        let early = Data(repeating: 9, count: 960)
        session.sendAudio(early)  // the microphone is running before the stream is open
        try await session.start(system: testSystem, tools: testTools)
        socket.gate(true)  // the socket takes nothing for now
        let chunks = (0..<50).map { index in Data(repeating: UInt8(index + 10), count: 960) }
        let began = Date()
        for chunk in chunks { session.sendAudio(chunk) }
        let took = Date().timeIntervalSince(began)
        socket.gate(false)
        let arrived = await until { socket.audio().count == 51 }
        let audio = socket.audio()
        await session.sendToolResult(ToolCall(id: "x", name: "act", arguments: [:]), result: ["ok": true])
        await session.stop()
        await seen.done()
        #expect(took < 0.5)  // never blocks, whatever the socket is doing
        #expect(arrived && audio == [early] + chunks)  // what was said while connecting, then every chunk, in order
        #expect(seen.got.last == .closed(nil) && socket.endedPolitely())
    }
}
