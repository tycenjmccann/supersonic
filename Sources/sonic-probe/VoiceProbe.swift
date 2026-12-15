import Foundation
import SonicKit
import SuperSonicTypes

/// Everything the session said, with the time it arrived.
actor Timeline {
    private(set) var events: [(at: Double, event: VoiceEvent)] = []
    private(set) var reply = Data()
    private let began = Date()
    private let everything: Bool
    private var audioInTurn = 0

    init(everything: Bool) { self.everything = everything }

    nonisolated func now() -> Double { Date().timeIntervalSince(began) }

    nonisolated func say(_ line: String) { print(String(format: "[%7.3f] %@", now(), line)) }

    func add(_ event: VoiceEvent) {
        events.append((now(), event))
        switch event {
        case .audio(let pcm):
            reply.append(pcm)
            audioInTurn += pcm.count
            if everything {
                say("<< audio \(pcm.count / 2 * 1000 / WavFile.rate) ms")
            } else if audioInTurn == pcm.count {
                say("<< audio (first of this reply)")
            }
        case .turnComplete, .interrupted:
            let name = event == .interrupted ? "interrupted" : "turnComplete"
            say("<< \(name)" + (audioInTurn > 0 ? String(format: "  (%.1f s of voice in this reply)", Double(audioInTurn) / 2 / Double(WavFile.rate)) : ""))
            audioInTurn = 0
        case .userSpeaking(let on): say("<< userSpeaking \(on)")
        case .userTranscript(let text): say("<< userTranscript \"\(text)\"")
        case .assistantText(let text): say("<< assistantText \"\(text)\"")
        case .toolCall(let call): say("<< toolCall \(call.name) \(call.arguments.json)")
        case .usage(let input, let output): if everything { say("<< usage in \(input) out \(output)") }
        case .notice(let text): say("<< notice \"\(text)\"")
        case .error(let text): say("<< ERROR \"\(text)\"")
        case .closed(let reason): say("<< closed" + (reason.map { " \"\($0)\"" } ?? ""))
        }
    }

    /// The first event since `since` that `match` accepts, waiting up to `timeout` seconds.
    func first(since: Double, timeout: Double, _ match: @Sendable (VoiceEvent) -> Bool) async -> (at: Double, event: VoiceEvent)? {
        let deadline = now() + timeout
        while true {
            if let found = events.first(where: { $0.at >= since && match($0.event) }) { return found }
            if now() > deadline { return nil }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func said(since: Double) -> String {
        events.filter { $0.at >= since }.compactMap {
            if case .assistantText(let text) = $0.event { return text.trimmingCharacters(in: .whitespaces) }
            return nil
        }.joined(separator: " ")
    }

    func usage() -> (input: Int, output: Int) {
        events.reduce((0, 0)) { total, item in
            if case .usage(let input, let output) = item.event { return (total.0 + input, total.1 + output) }
            return total
        }
    }

    func count(_ match: (VoiceEvent) -> Bool) -> Int { events.filter { match($0.event) }.count }
}

enum VoiceProbe {
    static let system =
        "You are a voice assistant on a Mac. Keep replies to one or two short sentences. "
        + "When the user asks about the weather, call the get_weather tool, then answer in a "
        + "few sentences describing the forecast for today and the next two days."
    static let tools = [
        ToolSpec(
            name: "get_weather", description: "Current weather and three-day forecast for a city.",
            schema: ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]])
    ]
    static let chunk = WavFile.rate * 40 / 1000 * 2  // 40 ms, the size the app's microphone sends

    static let isAudio: @Sendable (VoiceEvent) -> Bool = {
        if case .audio = $0 { return true }
        return false
    }
    static let isTool: @Sendable (VoiceEvent) -> Bool = {
        if case .toolCall = $0 { return true }
        return false
    }
    static let isTranscript: @Sendable (VoiceEvent) -> Bool = {
        if case .userTranscript = $0 { return true }
        return false
    }
    static func isNotice(_ text: String) -> @Sendable (VoiceEvent) -> Bool {
        { $0 == .notice(text) }
    }

    static func forecast(_ call: ToolCall) -> JSONValue {
        let city = call.arguments["city"]?.string ?? "there"
        return ["city": .string(city), "now": "54F light rain", "forecast": ["Tue 55F rain", "Wed 52F showers", "Thu 57F partly sunny"]]
    }

    static func run(_ arguments: inout Arguments) async -> Int32 {
        guard let wavPath = arguments.value("wav") else { return fail("say what to speak with --wav <file>\n\n\(Arguments.usage)") }
        let speech: Data
        var barge: Data?
        do {
            speech = try WavFile.read(wavPath)
            if let path = arguments.value("barge") { barge = try WavFile.read(path) }
        } catch {
            return fail("\(error)")
        }
        var options = NovaSonicOptions()
        if let age = arguments.number("renew-after") {
            options.renewAfter = age  // at the first quiet moment from here on
            options.renewBy = arguments.number("renew-by") ?? age + 30  // and forced, quiet or not, by this age
        }
        // --hold-tool: keep the first tool result back until the stream has been
        // renewed under it, to show that a result which outlives its stream still arrives.
        var holdTool = arguments.flag("hold-tool")
        let settings = arguments.settings
        let session = NovaSonicSession(
            settings: settings, voice: arguments.value("voice") ?? NovaSonicSession.defaultVoice,
            model: arguments.value("model") ?? NovaSonicSession.defaultModel, options: options)
        let log = Timeline(everything: arguments.flag("all-events"))
        var results: [(String, String)] = []
        func ms(_ later: Double, _ earlier: Double) -> String { String(format: "%.0f ms", (later - earlier) * 1000) }

        // Speak a clip at real-time pace in 40 ms chunks, then stop sending:
        // the session's own silence filler has to end the turn.
        func speak(_ pcm: Data, _ name: String) async -> (start: Double, end: Double) {
            let start = log.now()
            log.say(String(format: ">> speaking %@ (%.2f s)", name, Double(pcm.count) / 2 / Double(WavFile.rate)))
            var next = Date()
            for offset in stride(from: 0, to: pcm.count, by: chunk) {
                session.sendAudio(pcm.subdata(in: offset..<min(offset + chunk, pcm.count)))
                next += 0.04
                let wait = next.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            }
            log.say(">> \(name) done; the microphone goes silent (no more frames)")
            return (start, log.now())
        }

        // One spoken request: transcript, tool call, tool result, spoken reply, to the end of the turn.
        func request(_ label: String, _ pcm: Data, _ name: String, toTheEnd: Bool = true) async -> Bool {
            let (start, end) = await speak(pcm, name)
            guard let heard = await log.first(since: start, timeout: 12, isTranscript) else {
                log.say("!! no transcript within 12 s")
                return false
            }
            results.append(("\(label)speech end to transcript", ms(heard.at, end)))
            // The model either calls the tool or answers from what it already knows.
            guard let next = await log.first(since: start, timeout: 12, { isTool($0) || isAudio($0) }) else {
                log.say("!! no reply within 12 s")
                return false
            }
            if case .toolCall(let asked) = next.event {
                results.append(("\(label)speech end to tool call", ms(next.at, end)))
                var late = ""
                if holdTool {
                    holdTool = false
                    log.say(">> holding the tool result until the stream is renewed under it")
                    guard await log.first(since: start, timeout: options.renewBy + 30, isNotice(SonicNotice.renewed)) != nil else {
                        log.say("!! the stream was not renewed while the tool result was held")
                        return false
                    }
                    late = "late "
                }
                let sent = log.now()
                await session.sendToolResult(asked, result: forecast(asked))
                log.say(">> \(late)tool result sent")
                guard let audio = await log.first(since: sent, timeout: 12, isAudio) else {
                    log.say("!! no audio within 12 s of the tool result")
                    return false
                }
                results.append(("\(label)\(late)tool result to first audio", ms(audio.at, sent)))
                if !late.isEmpty {
                    _ = await log.first(since: sent, timeout: 25) { $0 == .turnComplete }
                    results.append(("said after the late tool result", "\"\(await log.said(since: sent))\""))
                }
            } else {
                results.append(("\(label)speech end to first audio, no tool", ms(next.at, end)))
            }
            if toTheEnd { _ = await log.first(since: next.at, timeout: 25) { $0 == .turnComplete } }
            return true
        }

        let dialled = Date()
        do {
            try await session.start(system: system, tools: tools)
        } catch {
            return fail("\(error)")
        }
        results.append(("connect", String(format: "%.0f ms", Date().timeIntervalSince(dialled) * 1000)))
        log.say("connected to \(arguments.value("model") ?? NovaSonicSession.defaultModel) in \(settings.region)")
        let pump = Task {
            for await event in session.events { await log.add(event) }
        }
        var ok = true
        try? await Task.sleep(nanoseconds: 1_000_000_000)  // only the silence filler feeds the stream here

        // 1. The spoken request.
        ok = await request("", speech, "the request", toTheEnd: barge == nil) && ok

        // 2. Barge-in: talk over the reply.
        if let barge {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let (start, _) = await speak(barge, "over the reply")
            if let cut = await log.first(since: start, timeout: 8, { $0 == .interrupted }) {
                results.append(("barge-in start to interrupted", ms(cut.at, start)))
            } else {
                log.say("!! the reply was not interrupted within 8 s")
                ok = false
            }
            if let call = await log.first(since: start, timeout: 10, isTool), case .toolCall(let asked) = call.event {
                await session.sendToolResult(asked, result: forecast(asked))
                log.say(">> tool result sent")
            }
            // The interrupted reply ends first; then the answer to what was said over it.
            if let cut = await log.first(since: start, timeout: 20, { $0 == .turnComplete }) {
                _ = await log.first(since: cut.at + 0.001, timeout: 25) { $0 == .turnComplete }
            }
        }

        // 3. Typed text, answered aloud.
        if let text = arguments.value("text") {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let mark = log.now()
            await session.sendText(text)
            log.say(">> typed: \"\(text)\"")
            if let audio = await log.first(since: mark, timeout: 12, isAudio) {
                results.append(("typed text to first audio", ms(audio.at, mark)))
                _ = await log.first(since: mark, timeout: 20) { $0 == .turnComplete }
                results.append(("reply to typed text", "\"\(await log.said(since: mark))\""))
            } else {
                log.say("!! no reply to typed text within 12 s")
                ok = false
            }
        }

        // 4. A quiet stream: nothing but the silence filler for a while, then it must still answer.
        if let idle = arguments.number("idle") {
            log.say(String(format: ">> idle for %.0f s (only the silence filler feeds the stream)", idle))
            try? await Task.sleep(nanoseconds: UInt64(idle * 1e9))
            let mark = log.now()
            await session.sendText("Say only the word ready.")
            if let audio = await log.first(since: mark, timeout: 12, isAudio) {
                results.append((String(format: "after %.0f s idle, typed text to first audio", idle), ms(audio.at, mark)))
                _ = await log.first(since: mark, timeout: 15) { $0 == .turnComplete }
            } else {
                log.say("!! the stream did not answer after the idle time")
                ok = false
            }
        }

        // 5. Renewal: the session opens a fresh stream by itself and the conversation goes on.
        if let age = arguments.number("renew-after"), !arguments.flag("hold-tool") {
            log.say(String(format: ">> waiting for the stream to reach %.0f s and renew at a quiet moment", age))
            let waited = log.now()
            if let renewed = await log.first(since: 0, timeout: max(0, age - waited) + 45, isNotice(SonicNotice.renewed)) {
                results.append(("renewed at stream age", String(format: "%.1f s (asked: %.0f s)", renewed.at, age)))
                try? await Task.sleep(nanoseconds: 500_000_000)
                let mark = log.now()
                await session.sendText("Which city did I ask about the weather for? Name the city.")
                log.say(">> typed after the renewal: which city did I ask about?")
                if let audio = await log.first(since: mark, timeout: 12, isAudio) {
                    results.append(("after renewal, typed text to first audio", ms(audio.at, mark)))
                }
                _ = await log.first(since: mark, timeout: 20) { $0 == .turnComplete }
                results.append(("remembers after renewal", "\"\(await log.said(since: mark))\""))
            } else {
                log.say("!! the stream was not renewed")
                ok = false
            }
        }

        // 6. A dropped socket: replaced without a `closed`, and it still hears and answers.
        if arguments.flag("drop") {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let mark = log.now()
            await session.simulateNetworkDrop()
            log.say(">> socket closed under the session")
            if let back = await log.first(since: mark, timeout: 40, isNotice(SonicNotice.reconnected)) {
                results.append(("dropped socket to reconnected", ms(back.at, mark)))
                try? await Task.sleep(nanoseconds: 500_000_000)
                ok = await request("after the drop, ", speech, "the request again") && ok
            } else {
                log.say("!! the stream did not come back")
                ok = false
            }
        }

        // 7. A last typed question, after everything else (to ask what it still remembers).
        if let text = arguments.value("then") {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let mark = log.now()
            await session.sendText(text)
            log.say(">> typed: \"\(text)\"")
            _ = await log.first(since: mark, timeout: 20) { $0 == .turnComplete }
            results.append(("reply to the last question", "\"\(await log.said(since: mark))\""))
        }

        try? await Task.sleep(nanoseconds: 800_000_000)
        let endedEarly = await log.count { if case .closed = $0 { return true } else { return false } } > 0
        let errors = await log.count { if case .error = $0 { return true } else { return false } }
        let statistics = await session.statistics()
        let stopping = Date()
        await session.stop()
        await pump.value
        results.append(("stop", String(format: "%.0f ms", Date().timeIntervalSince(stopping) * 1000)))

        let reply = await log.reply
        let out = arguments.value("out") ?? "sonic-probe-reply.wav"
        do { try WavFile.write(reply, to: out) } catch { log.say("!! could not save the reply: \(error)") }
        let usage = await log.usage()
        results += [
            ("reply audio saved", String(format: "%.1f s in %@", Double(reply.count) / 2 / Double(WavFile.rate), out)),
            ("streams renewed or replaced", "\(statistics.reconnects)"),
            ("frames that could not be read", "\(statistics.unreadableFrames)"),
            ("closed before stop()", "\(endedEarly)"), ("error events", "\(errors)"),
            ("tokens", "in \(usage.input), out \(usage.output)"),
        ]
        print("\n---- results ----")
        for (name, value) in results { print(name.padding(toLength: 46, withPad: " ", startingAt: 0) + value) }
        return ok && !endedEarly && errors == 0 ? 0 : 1
    }
}
