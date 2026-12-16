// The Nova Sonic voice stream: Bedrock's InvokeModelWithBidirectionalStream
// over a presigned WebSocket, without an AWS SDK. Every client message is an
// event-stream frame signed in a chain. The operation only takes signed
// requests, so a Bedrock API key cannot open it.
//
// What the service asks of a client, handled here:
//
// - Audio has to keep flowing. A turn only ends after some trailing silence,
//   and 55 s without audio frames ends the stream, so silence is sent while
//   the microphone is really quiet (`MicGaps`).
// - A stream lives 8 minutes at most, and 295 s without speech or text.
//   Before either limit a fresh stream is opened at a quiet moment and takes
//   over, with the system prompt, the tools and the recent turns replayed as
//   history. A moment is not quiet while the model still owes an answer. A
//   stream that drops is replaced the same way, retrying for about half a
//   minute.
// - The service never answers WebSocket pings, so none are sent.
// - Text that arrives while the model is talking cuts its reply short, the
//   way a barge-in does. So what the app sends on its own (a note) waits for
//   a quiet moment; what the user typed goes out at once.
import Foundation
import SuperSonicTypes

actor SonicCore {
    /// Microphone audio kept while a dropped stream is replaced: 2 s.
    static let backlogBytes = 2 * SonicWire.rate * 2

    let settings: AWSSettings
    let voice: String
    let model: String
    let options: NovaSonicOptions
    var internals: SonicInternals
    let meter: MicMeter

    nonisolated let events: AsyncStream<VoiceEvent>
    let output: AsyncStream<VoiceEvent>.Continuation

    var link: SonicLink?
    nonisolated let swap = AsyncLock()  // one renewal or recovery at a time
    var tasks: [UUID: Task<Void, Never>] = [:]
    var closers: [UUID: Task<Void, Never>] = [:]  // sockets being closed; never cancelled, so none is left open
    var keeper: Task<Void, Never>?

    var system = ""
    var tools: [ToolSpec] = []
    var memory: SonicMemory
    var pending = CallList()  // asked on the current stream
    var orphans = CallList()  // asked on a stream that has since ended
    var blocks: [String: (type: String, role: String, stage: String)] = [:]
    var notes: [HeldNote] = []
    var noteCount = 0
    var backlog: [Data] = []
    var backlogSize = 0
    var mic: MicGaps
    var micSends = 0  // microphone frames on their way out right now

    var userSpeaking = false
    var replyOpen = false  // the app has heard part of a reply that is not complete yet
    var owedAt: Double?  // since when the model has had something to answer
    var modelAt = -1e9  // the last sign of the model working on it
    var speakUntil = -1e9  // when the audio sent so far ends, if played as it arrives
    var lastVoice = -1e9
    var lastInteractive = 0.0
    var retryAt = -1e9
    var shortLives = 0
    var openedBefore = false
    var started = false
    var closing = false
    var dead = false
    /// `closed` has been sent: the event stream is finished.
    var ended = false

    var reconnects = 0
    /// Server frames that could not be read and were skipped.
    var malformed = 0

    init(
        settings: AWSSettings, voice: String, model: String, options: NovaSonicOptions = NovaSonicOptions(),
        internals: SonicInternals = SonicInternals(), meter: MicMeter = MicMeter()
    ) {
        self.settings = settings
        // The service knows voice ids in lower case only.
        let wanted = voice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.voice = wanted.isEmpty ? NovaSonicSession.defaultVoice : wanted
        self.model = model.isEmpty ? NovaSonicSession.defaultModel : model
        self.options = options
        self.internals = internals
        self.meter = meter
        self.memory = SonicMemory(budget: options.historyCharacters)
        self.mic = MicGaps(gap: options.fillerGap, lateLimit: max(0.05, (internals.tick ?? 0.1) / 2))
        (events, output) = AsyncStream.makeStream(of: VoiceEvent.self)
    }

    func now() -> Double { internals.clock() }

    func emit(_ event: VoiceEvent) { output.yield(event) }

    // MARK: Opening a stream

    nonisolated var host: String { "bedrock-runtime.\(settings.region).amazonaws.com" }

    nonisolated var url: String {
        "wss://\(host)/model/\(SigV4.percentEncode(model))/invoke-with-bidirectional-stream-websocket"
    }

    private func credentials() async throws -> AWSCredentials {
        do {
            return try await internals.resolver.credentials(for: settings)
        } catch {
            if internals.hasAPIKey() {
                throw SonicError(
                    .fatal,
                    "Nova Sonic needs an AWS sign-in. A Bedrock API key cannot open the voice stream: run "
                        + "`aws configure` or `aws sso login`, or set AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.")
            }
            throw SonicError(.fatal, "\(error)")
        }
    }

    /// Everything a stream is told before the microphone opens: session,
    /// prompt, the one SYSTEM block, the history, then the audio block.
    func setupEvents(_ link: SonicLink, history: [Turn]) -> [JSONValue] {
        let rate = JSONValue.number(Double(SonicWire.rate))
        let audioOut: JSONValue = [
            "mediaType": "audio/lpcm", "sampleRateHertz": rate, "sampleSizeBits": 16, "channelCount": 1,
            "voiceId": .string(voice), "encoding": "base64", "audioType": "SPEECH",
        ]
        var promptStart: [String: JSONValue] = [
            "promptName": .string(link.prompt), "textOutputConfiguration": ["mediaType": "text/plain"],
            "audioOutputConfiguration": audioOut,
        ]
        if !tools.isEmpty {
            let specs = tools.map { tool -> JSONValue in
                let spec: JSONValue = [
                    "name": .string(tool.name), "description": .string(tool.description),
                    "inputSchema": ["json": .string(tool.schema.json)],
                ]
                return ["toolSpec": spec]
            }
            promptStart["toolUseOutputConfiguration"] = ["mediaType": "application/json"]
            promptStart["toolConfiguration"] = ["tools": .array(specs)]
        }
        let inference: JSONValue = ["maxTokens": .number(Double(options.maxTokens)), "topP": 0.9, "temperature": 0.7]
        let turns: JSONValue = ["endpointingSensitivity": .string(SonicWire.sensitivity(options.silenceMs))]
        var events = [
            SonicWire.event("sessionStart", ["inferenceConfiguration": inference, "turnDetectionConfiguration": turns]),
            SonicWire.event("promptStart", .object(promptStart)),
        ]
        // The one SYSTEM block a stream may have; a second one ends it.
        events += SonicWire.textBlock(prompt: link.prompt, role: "SYSTEM", text: system, interactive: false)
        for turn in history {
            events += SonicWire.textBlock(prompt: link.prompt, role: turn.role, text: turn.text, interactive: false)
        }
        let audioIn: JSONValue = [
            "mediaType": "audio/lpcm", "sampleRateHertz": rate, "sampleSizeBits": 16, "channelCount": 1,
            "audioType": "SPEECH", "encoding": "base64",
        ]
        events.append(
            SonicWire.event(
                "contentStart",
                [
                    "promptName": .string(link.prompt), "contentName": .string(link.audio), "type": "AUDIO", "interactive": true,
                    "role": "USER", "audioInputConfiguration": audioIn,
                ]))
        return events
    }

    private func openOnce(_ history: [Turn]) async throws -> SonicLink {
        let credentials = try await credentials()
        let region = settings.region
        // Short expiry: the URL is used within the second.
        let signed = SigV4.presign(url: url, credentials: credentials, region: region, service: SonicWire.service, expires: 60)
        guard let target = URL(string: signed) else {
            throw SonicError(.fatal, "The Region name \(region) does not make a web address. Choose another in the settings.")
        }
        let socket: SonicSocket
        do {
            socket = try await internals.connector(target)
        } catch {
            throw SonicText.explainDial(error, region: region, model: model, host: host, workedBefore: openedBefore)
        }
        let seed = signed.components(separatedBy: "X-Amz-Signature=").last ?? ""
        let signer = EventSigner(credentials: credentials, region: region, service: SonicWire.service, seed: seed)
        let link = SonicLink(socket: socket, signer: signer, openedAt: now(), sendTimeout: internals.sendTimeout)
        do {
            try await link.sendAll(setupEvents(link, history: history))
            // A refusal (credentials, model, quota) is the first frame back.
            // Nothing yet is fine: the stream is open.
            link.first = try await socket.receive(timeout: internals.firstFrame)
            if let first = link.first {
                var decoder = EventStreamDecoder()
                for message in try decoder.feed(first) {
                    let (kind, body) = SonicWire.unpack(message)
                    if kind == "exception" {
                        throw SonicText.explain(
                            body["type"]?.string ?? "", body["message"]?.string ?? "", region: region, model: model)
                    }
                }
            }
            if closing || Task.isCancelled { throw CancellationError() }
            return link
        } catch {
            // Every way out but a ready stream closes the socket, a cancelled
            // caller included: an open one holds a session slot on the service.
            await letGo(link, limit: 1.0, endWait: min(1.0, internals.endWait))?.value
            switch error {
            case is SonicError, is CancellationError: throw error
            case is AWSError:
                throw SonicError(.retry, "Nova Sonic answered with data that could not be read. Try again in a moment.")
            default:
                throw SonicError(.retry, "Nova Sonic closed the voice stream while it was being set up. Try again in a moment.")
            }
        }
    }

    /// A ready stream. Cached credentials that were refused are looked up again once.
    func open(_ history: [Turn] = []) async throws -> SonicLink {
        do {
            return try await openOnce(history)
        } catch let refusal as SonicError where refusal.action == .auth {
            internals.resolver.forget()
        }
        return try await openOnce(history)
    }

    // MARK: Closing a stream

    private static func hangUp(_ link: SonicLink, politely: Bool, limit: Double, endWait: Double) async {
        if politely {
            let said = try? await withDeadline(limit) {
                try await link.sendAll([
                    SonicWire.event("contentEnd", ["promptName": .string(link.prompt), "contentName": .string(link.audio)]),
                    SonicWire.event("promptEnd", ["promptName": .string(link.prompt)]),
                    SonicWire.event("sessionEnd", [:]),
                ])
            }
            // `sessionEnd` does not end the stream on the service's side: it finishes what
            // it was generating and then sends `completionEnd`. A socket closed before that
            // is not a clean end for the service. So the stream is read to its
            // `completionEnd` first.
            // (Unless it has said so already: then nothing more is coming.)
            if said != nil, !link.completed { await untilCompletionEnd(link, within: endWait) }
        }
        _ = try? await withDeadline(2 * limit) { await link.socket.close() }
    }

    /// Reads what an ended stream still sends, up to its `completionEnd`, the socket
    /// closing, or the wait running out. What it says is dropped: the session is over.
    static func untilCompletionEnd(_ link: SonicLink, within seconds: Double, look: Double = 0.2) async {
        var decoder = EventStreamDecoder()
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            // The stream's own reader may have been handed the end while this was getting ready
            // to read (the service can answer the moment `sessionEnd` is written). So the wait
            // is made in short looks, and each one asks first whether the end has been heard.
            if link.completed { return }
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return }
            let data: Data?
            do {
                data = try await link.socket.receive(timeout: min(left, look))
            } catch is ReaderReplaced {
                continue  // the stream's own reader took the socket for one frame: it leaves again
            } catch {
                return  // the socket closed
            }
            guard let data else { continue }  // nothing in this look
            guard let messages = try? decoder.feed(data) else { return }  // its framing is lost
            if messages.contains(where: { SonicWire.unpack($0).kind == "completionEnd" }) {
                link.completed = true
                return
            }
        }
    }

    /// Close a stream in the background. The task is kept until it is done
    /// and `stop()` waits for it, so the socket is closed whatever happens to
    /// the caller.
    @discardableResult
    func letGo(_ link: SonicLink?, politely: Bool = true, limit: Double = 2.0, endWait: Double? = nil) -> Task<Void, Never>? {
        guard let link else { return nil }
        let id = UUID()
        let wait = endWait ?? internals.endWait
        let closer = Task.detached { [weak self] in
            await SonicCore.hangUp(link, politely: politely, limit: limit, endWait: wait)
            await self?.closed(id)
        }
        closers[id] = closer
        return closer
    }

    private func closed(_ id: UUID) { closers[id] = nil }

    func spawn(_ work: @escaping @Sendable (SonicCore) async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            await work(self)
            await self.finished(id)
        }
    }

    private func finished(_ id: UUID) { tasks[id] = nil }

    /// It is over, and not because the app asked: say why, then `closed`.
    func giveUp(_ why: SonicError) {
        guard !dead else { return }
        let last = link
        link = nil  // anyone waiting to send finds no stream
        dead = true
        letGo(last, politely: false)
        guard !closing, !ended else { return }
        ended = true
        emit(.error(why.description))
        emit(.closed(why.description))
        output.finish()
    }

    /// The stream in use is going away: close what the app has open (a
    /// half-heard reply, the user marked as speaking), and keep the tool
    /// calls it can no longer answer as tool results.
    func streamEnded() {
        if userSpeaking {
            userSpeaking = false
            emit(.userSpeaking(false))
        }
        if replyOpen {
            replyOpen = false
            emit(.turnComplete)
        }
        orphans.merge(pending)
        pending.removeAll()
        blocks.removeAll()
        owedAt = nil  // whatever was being answered will not arrive
    }

    /// `link` becomes the stream in use.
    func adopt(_ link: SonicLink) {
        streamEnded()
        lastInteractive = max(lastInteractive, link.openedAt)
        mic.start(now())
        openedBefore = true
        self.link = link
        spawn { await $0.read(link) }
    }

    // MARK: The session, as `NovaSonicSession` calls it

    func start(system: String, tools: [ToolSpec]) async throws {
        if closing || dead { throw SonicError(.fatal, "This voice session has ended. Start a new one.") }
        if started { return }
        self.system = system
        self.tools = tools
        let link = try await open()
        if closing {
            letGo(link)
            throw CancellationError()
        }
        started = true
        adopt(link)
        await flushBacklog(link)  // what was said while the stream was being opened
        if let beat = internals.tick { keeper = Task { [weak self] in await self?.keep(beat) } }
    }

    func sendAudio(_ pcm: Data) async {
        guard !pcm.isEmpty, !closing, !dead else { return }
        if SonicWire.voiced(pcm) { lastVoice = now() }
        guard let link else {  // no stream yet, or a dropped one is being replaced: keep the last two seconds
            backlog.append(pcm)
            backlogSize += pcm.count
            while backlogSize > Self.backlogBytes, !backlog.isEmpty { backlogSize -= backlog.removeFirst().count }
            return
        }
        micSends += 1
        await sendAudio(pcm, on: link)
        micSends -= 1
        mic.heard(now())  // when it has left, however long the socket took
    }

    func sendAudio(_ pcm: Data, on link: SonicLink) async {
        do {
            try await link.send(frame: SonicWire.audioInput(prompt: link.prompt, content: link.audio, pcm: pcm))
        } catch {
            lost(link)
        }
    }

    func flushBacklog(_ link: SonicLink) async {
        let kept = backlog
        backlog = []
        backlogSize = 0
        for pcm in kept { await sendAudio(pcm, on: link) }
    }

    /// A send failed: replace the stream now. The reader would notice a
    /// closed socket by itself, but not one that only stopped taking data.
    func lost(_ link: SonicLink) {
        guard link === self.link, !closing else { return }
        spawn { await $0.recover(link, SonicError(.retry, SonicText.dropped)) }
    }

    /// The stream in use; waits while a dropped one is being replaced, for as long as that can take.
    private func waitLink(after: SonicLink?) async -> SonicLink? {
        let deadline = Date().addingTimeInterval(internals.recoverDelays.reduce(0, +) + 15)
        while link == nil || link === after, !dead, !closing, !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard let link, link !== after else { return nil }
        return link
    }

    /// Send the events `build` makes for the stream in use. Renewal and
    /// recovery are held off while they go out, and if the stream dies under
    /// them they are built again for the next one. False when no stream took them.
    @discardableResult
    func deliver(_ build: (SonicLink) -> [JSONValue]) async -> Bool {
        var gone: SonicLink?
        for _ in 0..<3 {
            guard let link = await waitLink(after: gone) else { break }
            await swap.lock()
            defer { swap.unlock() }
            guard link === self.link else { continue }
            do {
                let events = build(link)
                try await link.sendAll(events)
                if !events.isEmpty { owedAt = now() }  // the model now has something to answer
                return true
            } catch {
                gone = link  // go again on the stream that replaces it
                lost(link)
            }
        }
        if !dead, !closing { emit(.notice("A message could not be sent: the voice stream dropped.")) }
        return false
    }

    /// Text the model answers aloud, like a spoken turn. What the user typed
    /// goes out at once. A note of the app's own (`[SuperSonic note] ...`) is
    /// held for a quiet moment instead: sent while the model talks it would
    /// cut the reply short.
    func sendText(_ text: String) async {
        guard !text.isEmpty else { return }
        if SonicNotes.isNote(text) {
            hold(text, remembered: true)
            await sendNotes(now())
            return
        }
        let sent = await deliver { SonicWire.textBlock(prompt: $0.prompt, role: "USER", text: text, interactive: true) }
        guard sent else { return }
        memory.remember("USER", text)
        lastInteractive = now()
    }

    private func hold(_ text: String, remembered: Bool) {
        noteCount += 1
        notes.append(HeldNote(id: noteCount, since: now(), text: text, remembered: remembered))
    }

    /// The oldest held note goes out when the moment is quiet, or when it has
    /// waited `noteMax`. One at a time: the model's answer to it is owed
    /// before the next. A note is only taken off the list once it is on a
    /// stream, so a renewal or a drop cannot lose it.
    func sendNotes(_ now: Double) async {
        guard let link, let held = notes.first else { return }
        guard quiet(now) || now - held.since >= options.noteMax else { return }
        if now - link.openedAt >= options.renewBy - options.owedMax {
            return  // this stream is about to be replaced, and the answer would go with it
        }
        await swap.lock()  // not in the middle of a renewal or a recovery
        defer { swap.unlock() }
        let now = self.now()
        guard link === self.link, notes.first?.id == held.id else { return }
        guard quiet(now) || now - held.since >= options.noteMax else {
            return  // someone started talking while the stream was busy
        }
        do {
            try await link.sendAll(SonicWire.textBlock(prompt: link.prompt, role: "USER", text: held.text, interactive: true))
        } catch {
            lost(link)  // it stays held for the stream that replaces this one
            return
        }
        notes.removeAll { $0.id == held.id }
        owedAt = self.now()
        lastInteractive = self.now()
        if held.remembered { memory.remember("USER", held.text) }
    }

    func sendToolResult(id: String, name: String, result: JSONValue) async {
        var late = false
        let sent = await deliver { link in
            late = !pending.contains(id)
            return late ? [] : SonicWire.toolResultBlock(prompt: link.prompt, toolUseID: id, result: result)
        }
        guard sent else { return }
        if !late {
            pending.remove(id)
            return
        }
        // The stream that asked has ended and the new one knows no such call:
        // the outcome goes over as a note, so it is not lost.
        orphans.remove(id)
        hold(SonicNotes.lateResult(tool: name, result: result, observing: options.observingTools), remembered: false)
        await sendNotes(now())
    }

    /// What a new stream is seeded with.
    func history() -> [Turn] {
        var running = orphans
        running.merge(pending)
        return memory.replay(running: SonicNotes.underWay(running, observing: options.observingTools))
    }

    func stop() async {
        guard !closing else { return }
        closing = true
        let last = link
        link = nil
        let running = Array(tasks.values) + [keeper].compactMap { $0 }
        for task in running { task.cancel() }
        letGo(last)
        // Readers end when their sockets close; none of this may hang a caller.
        _ = try? await withDeadline(8) { for task in running { await task.value } }
        while let closer = closers.first {
            await closer.value.value
            closers[closer.key] = nil
        }
        if !ended {
            ended = true
            emit(.closed(nil))
            output.finish()
        }
    }

    /// Close the socket under the session, as a network drop would (for the probe).
    func dropSocket() async {
        await link?.socket.close()
    }
}
