// A speaker that stops with voice still queued. Seen live: the app believed it
// was speaking for 103 seconds after 12 seconds of words, and everything it had
// to say next waited behind that.
import Testing
@testable import SonicAudio

@Suite struct SpeakerStallTests {
    @Test func voiceThatIsStillBeingHeardIsNotAStall() {
        var q = PlaybackQueue<String>()
        #expect(!q.stalled(now: 1_000, slack: 4))  // nothing waits: nothing can stall
        let a = q.add("a", seconds: 2, now: 100)
        _ = q.add("b", seconds: 3, now: 100.1)
        #expect(q.owed == 5)
        // The next piece lasts 2 s: within that and the slack, it is only playing.
        #expect(!q.stalled(now: 106, slack: 4))
        #expect(q.stalled(now: 106.2, slack: 4))
        // A piece is heard: the wait starts again, now for the 3 s piece.
        q.played(id: a.id, generation: a.generation, now: 102)
        #expect(q.owed == 3)
        #expect(!q.stalled(now: 108.9, slack: 4) && q.stalled(now: 109.1, slack: 4))
    }

    @Test func voiceThatKeepsArrivingIsNotAStallUntilItStops() {
        var q = PlaybackQueue<String>()
        _ = q.add("a", seconds: 0.5, now: 100)
        _ = q.add("b", seconds: 0.5, now: 104)  // more arrives: the speaker is given its time again
        #expect(!q.stalled(now: 108, slack: 4) && q.stalled(now: 108.6, slack: 4))
    }

    @Test func aFlushOrACureStartsTheWaitAgain() {
        var q = PlaybackQueue<String>()
        _ = q.add("a", seconds: 1, now: 100)
        #expect(q.stalled(now: 110, slack: 4))
        q.nudged(now: 110)  // the engine is being built again
        #expect(!q.stalled(now: 114.9, slack: 4) && q.stalled(now: 115.1, slack: 4))
        q.flush(now: 116)
        #expect(!q.stalled(now: 500, slack: 4) && q.owed == 0)
        // What was dropped leaves no length behind for the next voice.
        _ = q.add("b", seconds: 2, now: 600)
        #expect(q.owed == 2)
    }

    @Test func theFirstStallRebuildsTheEngineAndTheSecondDropsTheVoice() {
        #expect(VoiceProcessingAudio.cure(afterTries: 0) == .rebuild)
        #expect(VoiceProcessingAudio.cure(afterTries: 1) == .drop)
        #expect(VoiceProcessingAudio.cure(afterTries: 5) == .drop)
        // Past the second or so that voice processing takes to start, so starting is never taken for a stall.
        #expect(VoiceProcessingAudio.stallSlack >= 3)
    }
}
