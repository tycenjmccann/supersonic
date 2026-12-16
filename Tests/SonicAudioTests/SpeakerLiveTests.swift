// The speaker side on a real sound engine, playing silence. No microphone is opened
// and nothing can be heard.
import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import SonicAudio

@Suite(.serialized) struct SpeakerLiveTests {
    /// A Mac with nowhere to play sound (a build machine) cannot run these.
    static let hasOutput: Bool = {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
            && device != AudioObjectID(kAudioObjectUnknown)
    }()

    /// Silence, in the 40 ms pieces the voice stream delivers.
    static let piece = Data(count: 1920)

    /// True once the audio queue has done everything handed to it so far; false when it has not within `seconds`.
    static func answers(_ audio: VoiceProcessingAudio, within seconds: Double) -> Bool {
        let done = DispatchSemaphore(value: 0)
        audio.work.async { done.signal() }
        return done.wait(timeout: .now() + seconds) == .success
    }

    static func eventually(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    @Test(.enabled(if: hasOutput)) func voiceIsHeardOutAndThenTheSpeakerIsIdle() async throws {
        let audio = VoiceProcessingAudio(microphone: false)
        try audio.start()
        defer { audio.stop() }
        for _ in 0..<10 { audio.play(Self.piece) }  // 0.4 s
        #expect(audio.isPlaying)
        #expect(await Self.eventually(5) { !audio.isPlaying }, "0.4 s of voice was not reported as heard within 5 s")
    }

    /// Seen live, three sessions running: the user talked over the voice, and nothing was
    /// heard for the rest of the session. Emptying the speaker (`player.stop()`) waited for
    /// the player's "this piece has been heard" notice, and that notice was asking the
    /// engine a question `player.stop()` was holding the answer to.
    @Test(.enabled(if: hasOutput)) func talkingOverTheVoiceAgainAndAgainNeverJamsTheSpeaker() async throws {
        try await Self.talkOver(VoiceProcessingAudio(microphone: false), rounds: 20)
    }

    /// The same on the engine a session runs: microphone open, echo cancelling on. Only when
    /// asked for (SUPERSONIC_LIVE_MIC=1) and the process running the tests may already use
    /// the microphone, so it never makes macOS ask.
    @Test(.enabled(if: hasOutput && ProcessInfo.processInfo.environment["SUPERSONIC_LIVE_MIC"] == "1"
                   && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized))
    func talkingOverTheVoiceNeverJamsTheSpeakerWithTheMicrophoneOpen() async throws {
        try await Self.talkOver(VoiceProcessingAudio(), rounds: 20)
    }

    static func talkOver(_ audio: VoiceProcessingAudio, rounds: Int) async throws {
        try audio.start()
        defer { audio.stop() }
        try #require(Self.answers(audio, within: 10), "the sound engine did not start")
        for round in 0..<rounds {
            for _ in 0..<25 { audio.play(Self.piece) }  // a second of voice
            // Cut in while pieces are being reported as heard, at a different moment each round.
            try await Task.sleep(nanoseconds: UInt64(60_000_000 + (round % 8) * 11_000_000))
            audio.flush()
            #expect(!audio.isPlaying)
            guard Self.answers(audio, within: 3) else {
                Issue.record("the speaker jammed after \(round + 1) interruptions")
                return
            }
        }
        // And it still plays: new voice is heard out.
        for _ in 0..<5 { audio.play(Self.piece) }
        #expect(await Self.eventually(5) { !audio.isPlaying }, "voice after the interruptions was never heard out")
    }
}
