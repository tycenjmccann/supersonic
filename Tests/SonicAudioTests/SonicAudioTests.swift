import AVFoundation
import Foundation
import Testing
@testable import SonicAudio

/// The audio module's logic with generated buffers: nothing here opens the
/// microphone or plays a sound.
@Suite struct SonicAudioTests {
    /// Deinterleaved floats as the input node delivers them: a 440 Hz sine on
    /// the first channel at `amp`, at `others` on the rest.
    func buffer(rate: Double, channels: AVAudioChannelCount, seconds: Double, amp: Float, others: Float = 0) -> AVAudioPCMBuffer {
        let fmt = channels <= 2
            ? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false)!
            : AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false,
                            channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!)
        let n = AVAudioFrameCount(rate * seconds)
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        b.frameLength = n
        for ch in 0..<Int(channels) {
            let p = b.floatChannelData![ch]
            for i in 0..<Int(n) { p[i] = (ch == 0 ? amp : others) * Float(sin(2 * .pi * 440 * Double(i) / rate)) }
        }
        return b
    }

    func peak(_ s: [Int16]) -> Int { s.map { abs(Int($0)) }.max() ?? 0 }

    /// Half a second through a converter in tap-sized pieces (0.1 s), as the engine delivers it.
    func converted(rate: Double, channels: AVAudioChannelCount, amp: Float, others: Float = 0) throws -> [Int16] {
        let piece = buffer(rate: rate, channels: channels, seconds: 0.1, amp: amp, others: others)
        let conv = try #require(InputConverter(from: piece.format))
        return (0..<5).flatMap { _ in conv.convert(piece) }
    }

    /// One 40 ms chunk of a quiet tone, as the voice stream delivers audio.
    func voice(_ samples: Int = 1920) -> Data {
        PCM.data((0..<samples).map { Int16(3000 * sin(Double($0) / 4)) })
    }

    final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var data: [Data] = []
        private var pairs: [(at: Double, mic: Float, speaker: Float)] = []
        var chunks: [Data] { lock.withLock { data } }
        var levels: [(at: Double, mic: Float, speaker: Float)] { lock.withLock { pairs } }
        var loudest: Int { chunks.map { PCM.samples($0).map { abs(Int($0)) }.max() ?? 0 }.max() ?? 0 }
        func add(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        func add(_ mic: Float, _ speaker: Float) { lock.withLock { pairs.append((ProcessInfo.processInfo.systemUptime, mic, speaker)) } }
        func forget() { lock.withLock { data.removeAll(); pairs.removeAll() } }
    }

    /// Microphone sound for `seconds`, in tap-sized pieces (0.1 s) as the engine delivers it.
    func speak(into audio: VoiceProcessingAudio, seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 1) {
        for _ in 0..<Int((seconds / 0.1).rounded()) {
            audio.handle(buffer(rate: rate, channels: channels, seconds: 0.1, amp: 0.5, others: 0.5))
        }
    }

    /// An audio object that takes and queues audio but has no engine (as in the moment after `start`).
    func engineless() -> (VoiceProcessingAudio, Heard) {
        let audio = VoiceProcessingAudio()
        let heard = Heard()
        audio.onInput = { heard.add($0) }
        audio.onLevel = { heard.add($0, $1) }
        _ = audio.begin()
        return (audio, heard)
    }

    // MARK: Conversion in

    @Test func whateverTheInputDeliversBecomes24kMono16() throws {
        // Voice processing delivers the processed voice on three channels, at 48 or 24 kHz depending on the devices.
        for rate in [48_000.0, 24_000.0] {
            let out = try converted(rate: rate, channels: 3, amp: 0.5, others: 0.5)
            #expect(out.count > 12_000 - 1_920 && out.count <= 12_000, "\(rate): \(out.count) samples for half a second")
            #expect(peak(out) > 14_000 && peak(out) < 18_000, "\(rate): peak \(peak(out))")  // half of full scale, not louder, not thinned
        }
        // The first channel is the voice: what the others hold is not mixed in or averaged down.
        let first = peak(try converted(rate: 48_000, channels: 3, amp: 0.5, others: 0))
        #expect(first > 14_000 && first < 18_000, "peak \(first)")
        // A plain microphone at 44.1 or 48 kHz, one or two channels.
        for (rate, channels) in [(44_100.0, AVAudioChannelCount(1)), (48_000.0, 2), (16_000.0, 1)] {
            let out = try converted(rate: rate, channels: channels, amp: 0.5, others: 0.5)
            #expect(out.count > 12_000 - 1_920 && out.count <= 12_000, "\(rate)/\(channels): \(out.count)")
            #expect(peak(out) > 14_000 && peak(out) < 18_000, "\(rate)/\(channels): peak \(peak(out))")
        }
        // A headset microphone: one channel at 24 kHz goes through sample for sample.
        let same = try converted(rate: 24_000, channels: 1, amp: 0.25)
        #expect(same.count == 12_000 && peak(same) > 7_000 && peak(same) < 9_000)
    }

    @Test func microphoneAudioGoesOutIn40msChunksOfPCM16() {
        let (audio, heard) = engineless()
        speak(into: audio, seconds: 0.4)
        // 0.4 s is ten chunks; the resampler may still hold the last one.
        #expect(heard.chunks.count == 9 || heard.chunks.count == 10)
        #expect(heard.chunks.allSatisfy { $0.count == 1920 })  // 40 ms at 24 kHz, two bytes a sample
        #expect(heard.loudest > 14_000 && heard.loudest < 18_000)
        // What is left of a buffer waits for the next one: nothing is lost and no chunk is short.
        audio.handle(buffer(rate: 48_000, channels: 1, seconds: 0.07, amp: 0.5))
        audio.handle(buffer(rate: 48_000, channels: 1, seconds: 0.07, amp: 0.5))
        #expect((12...14).contains(heard.chunks.count) && heard.chunks.allSatisfy { $0.count == 1920 })
    }

    @Test func aFormatChangeUnderTheTapIsFollowed() {
        // After a hardware change the same tap delivers another format: the converter is made again for it.
        let (audio, heard) = engineless()
        speak(into: audio, seconds: 0.4)
        speak(into: audio, seconds: 0.4, rate: 24_000, channels: 3)
        speak(into: audio, seconds: 0.4, rate: 44_100, channels: 2)
        #expect(heard.chunks.count >= 27 && heard.chunks.count <= 30)  // 1.2 s
        #expect(heard.chunks.allSatisfy { $0.count == 1920 })
        let peaks = heard.chunks.map { PCM.samples($0).map { abs(Int($0)) }.max() ?? 0 }
        #expect(peaks.dropFirst(2).allSatisfy { $0 > 12_000 && $0 < 18_000 }, "\(peaks)")
    }

    @Test func levelsRunFromSilenceToFullScale() {
        #expect(PCM.level([Int16](repeating: 0, count: 480)) == 0)
        #expect(PCM.level([]) == 0)
        #expect(PCM.level(rms: 1) == 1 && PCM.level(rms: 2) == 1)
        #expect(abs(PCM.level(rms: pow(10, -25.0 / 20)) - 0.5) < 0.001)  // -25 dBFS is the middle
        #expect(PCM.level(rms: pow(10, -60.0 / 20)) == 0)  // below -50 dBFS shows as nothing
        let loud = (0..<480).map { Int16(16_000 * sin(Double($0) / 3)) }
        #expect(PCM.level(loud) > 0.8 && PCM.level(loud.map { $0 / 100 }) < PCM.level(loud))
    }

    @Test func theMeterHandsOutBurstsOneSliceATick() {
        var meter = LevelMeter()
        #expect(meter.next() == (0, 0))
        // The microphone tap delivers a tenth of a second at once: three slices. They go out one per tick, in order.
        meter.heard(0.9); meter.heard(0.7); meter.heard(0.5)
        meter.rendered([0.3, 0.4])
        #expect(meter.next() == (0.9, 0.3))
        #expect(meter.next() == (0.7, 0.4))
        // The speaker side has nothing new: it falls away instead of freezing at its last value.
        #expect(meter.next() == (0.5, 0.2))
        #expect(meter.next() == (0.25, 0.1))
        for _ in 0..<8 { _ = meter.next() }
        #expect(meter.next() == (0, 0))
        // A backlog (the ticks were held up): the display must not run a fifth of a second behind. Skip to the newest.
        for i in 1...10 { meter.heard(Float(i) / 10) }
        #expect(meter.next().mic == 0.8)
        #expect(meter.next().mic == 0.9 && meter.next().mic == 1.0)
        meter.heard(0.6)
        meter.reset()
        #expect(meter.next() == (0, 0))
    }

    @Test func levelsReachTheDisplayAtASteadyPace() {
        let (audio, heard) = engineless()
        audio.handle(buffer(rate: 48_000, channels: 1, seconds: 0.1, amp: 0.5))
        audio.handle(buffer(rate: 48_000, channels: 1, seconds: 0.1, amp: 0.5))  // two bursts: five slices
        Thread.sleep(forTimeInterval: 0.62)
        let levels = heard.levels
        // 25 a second, whatever the taps do.
        #expect(levels.count >= 12 && levels.count <= 17, "\(levels.count) in 0.6 s")
        let gaps = zip(levels.dropFirst(), levels).map { $0.at - $1.at }
        #expect(gaps.allSatisfy { $0 > 0.02 && $0 < 0.09 }, "\(gaps)")
        // The burst is spread over the ticks that follow, then the level falls to nothing; the speaker is silent.
        let loud = levels.filter { $0.mic > 0.8 }.count
        #expect(loud >= 3 && loud <= 5 && levels.last?.mic == 0)
        #expect(levels.allSatisfy { $0.speaker == 0 })
        // Stopped, nothing more is reported.
        audio.stop()
        Thread.sleep(forTimeInterval: 0.1)
        let after = heard.levels.count
        Thread.sleep(forTimeInterval: 0.2)
        #expect(heard.levels.count == after)
    }

    // MARK: Conversion out

    @Test func theModelsVoiceBecomesAPlayableBuffer() throws {
        let samples: [Int16] = [0, 16384, -32768, 32767, -16384, 1]
        let bytes = PCM.data(samples)
        #expect(Array(bytes.prefix(4)) == [0x00, 0x00, 0x00, 0x40])  // little-endian on the wire
        #expect(PCM.samples(bytes) == samples)
        let buf = try #require(PCM.buffer(bytes))
        #expect(buf.format.sampleRate == 24_000 && buf.format.channelCount == 1 && buf.frameLength == 6)
        let out = Array(UnsafeBufferPointer(start: buf.floatChannelData![0], count: 6))
        #expect(out == [0, 0.5, -1, Float(32767) / 32768, -0.5, Float(1) / 32768])
        // An odd byte at the end is not a sample; nothing is nothing to play.
        #expect(PCM.buffer(bytes + Data([7]))?.frameLength == 6)
        #expect(PCM.buffer(Data()) == nil && PCM.buffer(Data([1])) == nil)
    }

    @Test func aSampleCutInTwoBetweenChunksIsPutTogetherAgain() {
        let (audio, _) = engineless()
        // The network cuts where it likes. One byte is no sample yet; with the next byte it is.
        audio.play(Data([0x34]))
        #expect(!audio.isPlaying)
        audio.play(Data([0x12]))
        #expect(audio.isPlaying)
        // A flush forgets the half: the next chunk starts on a sample again, so half a sample alone is nothing.
        audio.play(Data([0x01, 0x02, 0x03]))
        audio.flush()
        audio.play(Data([0x04]))
        #expect(!audio.isPlaying)
    }

    // MARK: The queue, flush and isPlaying

    @Test func isPlayingLastsUntilTheLastBufferHasSounded() {
        var q = PlaybackQueue<String>()
        #expect(!q.isPlaying)
        let a = q.add("a"), b = q.add("b"), c = q.add("c")
        #expect(q.isPlaying && q.waiting.map(\.buffer) == ["a", "b", "c"])
        #expect(a.id < b.id && b.id < c.id)
        q.played(id: a.id, generation: a.generation, now: 10)
        #expect(q.isPlaying && q.waiting.map(\.buffer) == ["b", "c"])  // queued is not heard: still playing
        // A notice that skips one: everything before it has sounded too.
        q.played(id: c.id, generation: c.generation, now: 11)
        #expect(!q.isPlaying && q.idleSince == 11)
        // A late notice for what is already gone changes nothing.
        q.played(id: b.id, generation: b.generation, now: 12)
        #expect(!q.isPlaying && q.idleSince == 11)
        // The next reply.
        let d = q.add("d")
        #expect(q.isPlaying && d.id > c.id)
    }

    @Test func aFlushDropsEverythingAndOldNoticesNoLongerCount() {
        var q = PlaybackQueue<String>()
        let a = q.add("a")
        _ = q.add("b")
        q.flush(now: 20)
        #expect(!q.isPlaying && q.waiting.isEmpty && q.idleSince == 20)
        // The reply after the interruption, then a "played" notice from the one that was dropped
        // (stopping the player reports its buffers): the new reply must not lose a buffer to it.
        let c = q.add("c")
        #expect(c.generation != a.generation)
        q.played(id: c.id, generation: a.generation, now: 21)
        q.played(id: a.id, generation: a.generation, now: 21)
        #expect(q.isPlaying && q.waiting.map(\.buffer) == ["c"])
        q.played(id: c.id, generation: c.generation, now: 22)
        #expect(!q.isPlaying && q.idleSince == 22)
    }

    @Test func voiceNotYetHeardSurvivesANewEngine() {
        var q = PlaybackQueue<String>()
        let a = q.add("a"), b = q.add("b")
        q.played(id: a.id, generation: a.generation, now: 30)
        let c = q.add("c")
        // The hardware changed: the system stops the engine, and the player reports "b" and "c" as
        // played. They were cut off, not heard.
        q.played(id: b.id, generation: b.generation, engineRunning: false, now: 31)
        q.played(id: c.id, generation: c.generation, engineRunning: false, now: 31)
        #expect(q.isPlaying && q.waiting.map(\.buffer) == ["b", "c"])
        // The engine is taken down; whatever it still reports no longer counts, running or not.
        q.engineGone()
        q.played(id: c.id, generation: c.generation, now: 31)
        #expect(q.isPlaying && q.waiting.map(\.buffer) == ["b", "c"])
        q.played(id: b.id, generation: q.generation, now: 32)
        // The new engine plays them, under the new generation.
        #expect(q.waiting.map(\.buffer) == ["c"])
        q.played(id: c.id, generation: q.generation, now: 33)
        #expect(!q.isPlaying && q.idleSince == 33)
    }

    @Test func playQueuesFlushSilencesAndStopForgets() {
        let audio = VoiceProcessingAudio()
        // Before a session starts nothing is taken.
        audio.play(voice())
        #expect(!audio.isPlaying)
        _ = audio.begin()
        // The engine needs most of a second to come up: what arrives meanwhile waits, and counts as playing.
        for _ in 0..<12 { audio.play(voice()) }
        #expect(audio.isPlaying)
        audio.flush()
        #expect(!audio.isPlaying)  // at once, for the caller
        audio.play(voice())
        #expect(audio.isPlaying)
        audio.stop()
        #expect(!audio.isPlaying)
        audio.play(voice())
        #expect(!audio.isPlaying)
        audio.work.sync {}
        #expect(audio.engine == nil)
    }

    // MARK: Mute, half duplex, warm-up

    @Test func theGateDecidesWhenTheMicrophoneGoesThrough() {
        var gate = MicGate()
        // Echo cancellation works: open also while the model speaks (the user can talk over it).
        #expect(gate.open(playing: true, quietFor: 0, now: 100) && gate.open(playing: false, quietFor: 9, now: 100))
        // Muted: never.
        gate.muted = true
        #expect(!gate.open(playing: false, quietFor: 9, now: 100) && !gate.open(playing: true, quietFor: 0, now: 100))
        gate.muted = false
        // Half duplex: closed while the model's voice plays and until the room has gone quiet.
        gate.halfDuplex = true
        #expect(!gate.open(playing: true, quietFor: 0, now: 100))
        #expect(!gate.open(playing: false, quietFor: MicGate.tail - 0.01, now: 100))
        #expect(gate.open(playing: false, quietFor: MicGate.tail, now: 100))
        gate.halfDuplex = false
        // A new echo canceller: closed for its first moment of voice, once.
        gate.warmUpDue = true
        #expect(gate.open(playing: false, quietFor: 9, now: 100))  // nothing played yet: nothing to cancel
        gate.voiceStarts(now: 100)
        #expect(!gate.open(playing: true, quietFor: 0, now: 100.1) && !gate.open(playing: true, quietFor: 0, now: 100 + MicGate.warmUp - 0.01))
        #expect(gate.open(playing: true, quietFor: 0, now: 100 + MicGate.warmUp))
        gate.voiceStarts(now: 200)  // the next reply: the canceller knows the room by now
        #expect(gate.open(playing: true, quietFor: 0, now: 200.1))
    }

    @Test func mutedSendsSilenceAndTheStreamKeepsItsTime() {
        let (audio, heard) = engineless()
        audio.setMuted(true)
        #expect(audio.isMuted)
        speak(into: audio, seconds: 0.4)
        // As many chunks of the same size as unmuted, all silence, and the microphone level shows nothing.
        #expect(heard.chunks.count >= 9 && heard.chunks.allSatisfy { $0.count == 1920 })
        #expect(heard.loudest == 0)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(heard.levels.count >= 4 && heard.levels.allSatisfy { $0.mic == 0 })
        audio.setMuted(false)
        #expect(!audio.isMuted)
        speak(into: audio, seconds: 0.4)
        #expect(heard.loudest > 14_000)
    }

    @Test func halfDuplexClosesTheMicrophoneWhileTheModelSpeaks() {
        let (audio, heard) = engineless()
        audio.gate.halfDuplex = true
        #expect(audio.isHalfDuplex)
        audio.play(voice())
        speak(into: audio, seconds: 0.4)
        #expect(heard.chunks.count >= 9 && heard.loudest == 0)  // silence in its place, not a gap
        // With echo cancellation the same moment goes through.
        let (full, fullHeard) = engineless()
        full.play(voice())
        speak(into: full, seconds: 0.4)
        #expect(!full.isHalfDuplex && fullHeard.loudest > 14_000)
    }

    @Test func aNewEchoCancellerGetsItsFirstMomentOfVoiceInSilence() {
        let (audio, heard) = engineless()
        audio.gate.warmUpDue = true  // as after voice processing has started
        speak(into: audio, seconds: 0.2)
        #expect(heard.loudest > 14_000)  // nothing is playing: the user is heard from the start
        heard.forget()
        audio.play(voice())  // the model's first words
        speak(into: audio, seconds: 0.2)
        #expect(heard.chunks.count >= 4 && heard.loudest == 0)
        Thread.sleep(forTimeInterval: MicGate.warmUp + 0.05)
        heard.forget()
        speak(into: audio, seconds: 0.2)
        #expect(heard.loudest > 14_000)  // from then on the user can talk over it
    }

    // MARK: Hardware changes

    @Test func aHardwareNoticeRebuildsOnlyWhenSomethingChanged() {
        // Not running: nothing to rebuild, whatever happened.
        #expect(!VoiceProcessingAudio.reopens(.defaultDevice, capturing: false, engineRunning: false, sameFormat: false))
        #expect(!VoiceProcessingAudio.reopens(.configuration, capturing: false, engineRunning: false, sameFormat: false))
        // Another default device (headphones in or out): always, or the engine stays on the old one.
        #expect(VoiceProcessingAudio.reopens(.defaultDevice, capturing: true, engineRunning: true, sameFormat: true))
        // The engine's own notice: when it stopped the engine, or the input now delivers another format.
        #expect(VoiceProcessingAudio.reopens(.configuration, capturing: true, engineRunning: false, sameFormat: true))
        #expect(VoiceProcessingAudio.reopens(.configuration, capturing: true, engineRunning: true, sameFormat: false))
        // One also comes while voice processing starts: rebuilding for it would start it again, for ever.
        #expect(!VoiceProcessingAudio.reopens(.configuration, capturing: true, engineRunning: true, sameFormat: true))
    }

    @Test func openingIsTriedThreeTimesThenGivenUp() {
        // A device that was just plugged in needs a moment.
        #expect(VoiceProcessingAudio.retry(afterFailed: 1) == 0.5 && VoiceProcessingAudio.retry(afterFailed: 2) == 1.0)
        #expect(VoiceProcessingAudio.retry(afterFailed: 3) == nil && VoiceProcessingAudio.retry(afterFailed: 9) == nil)
        #expect(VoiceProcessingAudio.cannotOpen.contains("microphone") && VoiceProcessingAudio.cannotOpen.contains("System Settings"))
        #expect(VoiceProcessingAudio.noPermission.contains("Privacy & Security"))
    }

    @Test func onlyAFormatWithARateAndChannelsCanCarryATap() {
        #expect(VoiceProcessingAudio.usable(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!))
        #expect(VoiceProcessingAudio.usable(buffer(rate: 24_000, channels: 3, seconds: 0.01, amp: 0).format))
        // A device on its way in or out reports no rate; a tap on that format would end the app.
        var noRate = AudioStreamBasicDescription(
            mSampleRate: 0, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        let gone = try? #require(AVAudioFormat(streamDescription: &noRate))
        if let gone { #expect(!VoiceProcessingAudio.usable(gone)) }
    }

    // MARK: The shim

    @Test func anObjectiveCExceptionBecomesAnErrorNotTheEndOfTheApp() {
        // What AVAudioEngine does on a format the hardware cannot do.
        do {
            try VoiceProcessingAudio.guarded {
                NSException(name: .internalInconsistencyException, reason: "required condition is false: format", userInfo: nil).raise()
            }
            Issue.record("expected an error")
        } catch let error as SonicAudioError {
            #expect(error.description == "required condition is false: format")
        } catch {
            Issue.record("unexpected error \(error)")
        }
        // A Swift error comes through as itself; without one the work is done and nothing is thrown.
        #expect(throws: SonicAudioError("mine")) { try VoiceProcessingAudio.guarded { throw SonicAudioError("mine") } }
        var ran = false
        #expect(throws: Never.self) { try VoiceProcessingAudio.guarded { ran = true } }
        #expect(ran)
    }
}
