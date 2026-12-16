// What the session does with each event from the voice model, and with the
// microphone and the levels. One task calls `handle`, in order; nothing here
// waits on a tool.
import Foundation
import SuperSonicTypes

extension AgentSession {
    // MARK: - Audio path

    func microphone(_ pcm: Data) {
        let open = lock.withLock { state.running && !state.connecting && !state.status.muted }
        if open { voice.sendAudio(pcm) }
    }

    func levels(_ mic: Float, _ speaker: Float) {
        let now = clockNow()
        change { s in
            guard s.running, now - s.lastLevelAt >= options.levelEvery else { return }
            s.lastLevelAt = now
            s.status.micLevel = s.status.muted ? 0 : mic
            s.status.speakerLevel = speaker
        }
    }

    // MARK: - Events

    func handle(_ event: VoiceEvent) {
        let now = clockNow()
        switch event {
        case .userSpeaking(let talking):
            if talking { gate.userStartedSpeaking() }
            change { s in
                s.userTalking = talking
                s.lastUserVoiceAt = now
                if talking {
                    s.quiet = false
                    s.status.error = nil
                } else {
                    s.timing.begin(at: now, typed: false)
                    s.awaiting = true
                    s.awaitingSince = now
                }
            }

        case .userTranscript(let text):
            let agentSaid = lock.withLock { state.lastSaid }
            gate.userSpoke(text, agentSaid: agentSaid)
            let stillHalted = gate.isHalted
            change { s in
                s.status.heard = text
                s.status.error = nil
                s.lastUserVoiceAt = now
                s.timing.transcript(text, at: now)
                s.quietSinceReply = false
                s.awaiting = true
                s.awaitingSince = now
                s.turnOpen = true
                s.turnTouched = now
                s.replyOpen = false
                if !stillHalted { s.quiet = false }
            }
            trace(.heard(text))
            stopIfAsked(text)

        case .assistantText(let text):
            let shown = change { s -> Bool in
                guard !s.quiet else { return false }
                if !s.replyOpen {
                    // The same words again with nothing in between: not said twice.
                    s.skippingReply = s.quietSinceReply && now - s.finishedReplyAt < 8
                        && (s.finishedReply == text || s.finishedReply.hasPrefix(text + " "))
                    if !s.skippingReply { s.said = "" }
                    s.replyOpen = true
                }
                guard !s.skippingReply else { return false }
                // The service can send a sentence twice (before and after it is spoken).
                if !s.said.contains(text) { s.said = s.said.isEmpty ? text : s.said + " " + text }
                s.status.saying = s.said
                s.lastSaid = s.said
                s.turnOpen = true
                s.turnTouched = now
                return true
            }
            if shown { trace(.said(text)) }

        case .audio(let pcm):
            let play = change { s -> Bool in
                guard s.running, !s.quiet, !s.skippingReply else { return false }
                s.modelTalking = true
                s.lastAudioAt = now
                s.awaiting = false
                s.afterTool = false
                s.turnOpen = true
                s.turnTouched = now
                s.status.error = nil
                s.timing.audio(at: now)
                return true
            }
            if play { audio.play(pcm) }

        case .toolCall(let call):
            let queued = change { s -> Queued in
                // Calls that arrive together are one burst: one plan of the model's.
                if now - s.lastCallAt > 0.08 {
                    s.batch += 1
                    s.batchSize = 0
                    s.batchStale = s.toolsInFlight > 0 || now - s.lastResultAt < options.thinkingTime
                    s.batchSizes = s.batchSizes.filter { $0.key > s.batch - 8 }
                }
                s.lastCallAt = now
                s.batchSize += 1
                s.batchSizes[s.batch] = s.batchSize
                let queued = Queued(call: call, batch: s.batch, index: s.batchSize - 1, stale: s.batchStale)
                s.quietSinceReply = false
                s.toolsInFlight += 1
                s.awaiting = false
                s.afterTool = false
                s.turnOpen = true
                s.turnTouched = now
                s.status.error = nil
                s.timing.toolCalled(at: now)
                return queued
            }
            trace(.toolCall(call))
            lock.withLock { toolIn }?.yield(queued)

        case .interrupted:
            // The user talked over the model: stop the speaker before anything else.
            audio.flush()
            change { s in
                s.modelTalking = false
                s.replyOpen = false
                s.skippingReply = false
                s.quietSinceReply = false
                s.turnOpen = false
                s.status.saying = ""
                s.lastModelVoiceAt = now
            }
            trace(.interrupted)

        case .turnComplete:
            change { s in
                if s.replyOpen, !s.skippingReply, !s.said.isEmpty {
                    s.finishedReply = s.said
                    s.quietSinceReply = true
                }
                if s.replyOpen { s.finishedReplyAt = now }
                s.skippingReply = false
                s.awaiting = false
                s.afterTool = false
                s.replyOpen = false
                s.turnOpen = false
                s.timing.turnEnded(at: now)
            }

        case .usage(let input, let output):
            lock.withLock { state.usage = (input, output) }

        case .notice(let text):
            change { s in
                s.status.notice = text
                s.noticeAt = now
            }
            trace(.info(text))

        case .error(let text):
            change { s in s.status.error = text }
            trace(.info("error: " + text))

        case .closed(let reason):
            trace(.info(reason.map { "closed: " + $0 } ?? "closed"))
            Task { [weak self] in await self?.shutDown(error: reason) }
        }
    }

    /// The event stream ended without saying why.
    func streamEnded() {
        guard lock.withLock({ state.running }) else { return }
        Task { [weak self] in await self?.shutDown(error: "The voice session ended unexpectedly. Start again.") }
    }

    /// "Stop", said or typed while tools are running, stops them. No model
    /// decides this: the words are enough.
    func stopIfAsked(_ text: String) {
        guard Self.asksToStop(text) else { return }
        // "Stop recording" is a request for the record tool, not the order to stop everything.
        if hasVideo, Self.namesRecording(text) { return }
        let (busy, task, race) = lock.withLock { (state.toolsInFlight > 0 || state.afterTool, state.currentTool, state.race) }
        guard busy else { return }
        gate.halt()
        change { s in
            s.acting = false
            s.status.target = nil
            s.status.doing = "Stopped"
        }
        task?.cancel()
        race?.finish(Reply.stopped)
        runner.jobs.cancel()
        trace(.halted)
    }

    static func namesRecording(_ text: String) -> Bool {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).contains { $0.hasPrefix("record") }
    }

    static func asksToStop(_ text: String) -> Bool {
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty, words.count <= 5 else { return false }
        if words.contains(where: { ["stop", "cancel", "halt", "abort"].contains($0) }) { return true }
        let phrase = words.joined(separator: " ")
        return ["wait", "wait wait", "hold on", "never mind", "nevermind", "no no", "no no no"].contains(phrase)
    }
}
