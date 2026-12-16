// The tool loop and the clock: tool calls run one at a time in the order
// asked, each answered once; the ticker does what depends on time passing
// (the speaker running dry, a reply that never comes, notes waiting for quiet).
import Foundation
import SuperSonicTypes

extension AgentSession {
    // MARK: - Tools

    func runTool(_ queued: Queued) async {
        let call = queued.call
        // One result per call, even if the service repeats the call.
        let first = change { s -> Bool in
            if s.answered.insert(call.id).inserted { return true }
            s.toolsInFlight = max(0, s.toolsInFlight - 1)
            return false
        }
        guard first else { return }
        let context = lock.withLock {
            CallContext(batch: queued.batch, index: queued.index, size: state.batchSizes[queued.batch] ?? 1, stale: queued.stale,
                        moreQueued: state.toolsInFlight > 1)
        }
        let started = clockNow()
        let runner = self.runner
        let task = Task { await runner.run(call, context) }
        let race = FirstResult()
        lock.withLock {
            state.currentTool = task
            state.race = race
        }
        // A drawing is a model's thinking and then the pen's travel: it gets longer than a click.
        let result = await race.first(of: task, limit: call.name == "draw" ? max(options.toolLimit, options.drawLimit) : options.toolLimit)
        let ended = clockNow()
        await voice.sendToolResult(call, result: result)
        let sent = clockNow()
        change { s in
            s.currentTool = nil
            s.race = nil
            s.toolsInFlight = max(0, s.toolsInFlight - 1)
            s.acting = false
            s.status.target = nil
            if s.status.doing != "Stopped" { s.status.doing = "" }
            s.awaiting = true
            s.awaitingSince = sent
            s.afterTool = true
            s.turnTouched = sent
            s.lastResultAt = sent
            s.timing.toolFinished(call.name, ran: ended - started, resultAt: sent)
        }
        trace(.toolResult(call, result, seconds: ended - started))
    }

    func toolProgress(_ update: ToolProgress) {
        change { s in
            guard s.running, s.toolsInFlight > 0, !gate.isHalted else { return }
            s.status.doing = update.doing
            s.status.target = update.target
            s.acting = update.acting
        }
    }

    // MARK: - Time

    func tick() async {
        let now = clockNow()
        let playing = audio.isPlaying
        // A speaker that never reports its voice as heard would hold "speaking" for ever, and
        // with it every note waiting to be said (seen live: a video's answer never came).
        let stuck = lock.withLock { state.running && state.modelTalking && playing && now - state.lastAudioAt > options.speakerPatience }
        if stuck {
            audio.flush()
            trace(.info("the speaker did not finish its voice: it was emptied"))
        }
        let note = change { s -> String? in
            guard s.running, !s.connecting else { return nil }
            if s.modelTalking, !playing || stuck, now - s.lastAudioAt > options.playbackHold {
                s.modelTalking = false
                s.lastModelVoiceAt = now
            }
            if s.awaiting, now - s.awaitingSince > options.replyWait {
                s.awaiting = false
                s.afterTool = false
            }
            if s.turnOpen, now - s.turnTouched > options.replyWait { s.turnOpen = false }
            if s.status.notice != nil, now - s.noticeAt > 4 { s.status.notice = nil }
            if s.status.doing == "Stopped", s.toolsInFlight == 0, now - s.turnTouched > 1.5 { s.status.doing = "" }
            // A note goes in only into silence: the user quiet, no tool running,
            // no reply owed or under way, and the speaker run dry.
            guard !s.notes.isEmpty, s.status.error == nil, !s.quiet, !s.userTalking, !s.modelTalking, !playing || stuck, s.toolsInFlight == 0,
                !s.awaiting, !s.turnOpen, now - s.lastUserVoiceAt >= options.noteQuiet,
                now - s.lastModelVoiceAt >= min(0.3, options.noteQuiet)
            else { return nil }
            s.awaiting = true
            s.awaitingSince = now
            s.turnOpen = true
            s.turnTouched = now
            return s.notes.removeFirst()
        }
        if let note {
            trace(.note(note))
            await voice.sendText(AgentPrompt.notePrefix + note)
        }
    }
}
