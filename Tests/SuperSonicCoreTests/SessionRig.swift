// One session wired to fakes and to a clock the test owns, with helpers to
// play the user and the model. The session has no beat of its own here: time
// passes only when the test calls `pass`, so nothing depends on how fast
// the machine is.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

struct SessionRig {
    let clock = TestClock()
    let voice = FakeVoice()
    let audio = FakeAudio()
    let mac: FakeMac
    let sight = FakeSight()
    let session: AgentSession
    let statuses = Box<AgentStatus>()
    let traces = Box<AgentTrace>()
    private let marks = Box<Int>()

    init(
        _ screen: ScreenSnapshot = Screens.directory, video: VideoParts? = nil, drawing: DrawParts? = nil,
        _ configure: (inout AgentOptions) -> Void = { _ in }
    ) {
        var options = AgentOptions()
        options.runner = .instant
        options.clock = clock.agentClock
        options.tick = nil
        options.levelEvery = 0
        configure(&options)
        mac = FakeMac(screen, clock: clock)
        session = AgentSession(voice: voice, audio: audio, mac: mac, sight: sight, video: video, drawing: drawing, options: options)
        let statuses = self.statuses, traces = self.traces
        session.onStatus = { statuses.add($0) }
        session.onTrace = { traces.add($0) }
    }

    /// Started and connected.
    func started() async -> SessionRig {
        await session.start()
        await eventually("listening") { session.status.phase == .listening }
        return self
    }

    /// Returns once the session has handled every event emitted so far. Events are
    /// handled in order, so a marker sent last is handled last.
    func caughtUp() async {
        marks.add(0)
        let mark = 1_000_000 + marks.all.count
        voice.emit(.usage(inputTokens: mark, outputTokens: 0))
        await eventually("the session handled its events") { session.usage.input == mark }
    }

    /// Returns once every event has been handled and no tool call is waiting or running.
    func idle() async {
        await caughtUp()
        await eventually("no tool call left") { session.lock.withLock { session.state.toolsInFlight } == 0 }
    }

    /// Time passes: the clock moves and the session does whatever was due.
    func pass(_ seconds: Double) async {
        await caughtUp()
        clock.advance(by: seconds)
        await session.tick()
    }

    /// The user says something: the service hears them start, stop, and then gives the words.
    func say(_ words: String) {
        voice.emit(.userSpeaking(true))
        voice.emit(.userSpeaking(false))
        voice.emit(.userTranscript(words))
    }

    /// The model speaks a sentence: text, some audio, the end of its turn. The speaker is still playing it.
    func modelSays(_ sentence: String, chunks: Int = 2) {
        voice.emit(.assistantText(sentence))
        for _ in 0..<chunks { voice.emit(.audio(Data(count: 960))) }
        voice.emit(.turnComplete)
    }

    /// The model says a sentence, the speaker plays it to the end, and a moment passes.
    func modelSpoke(_ sentence: String) async {
        modelSays(sentence)
        await caughtUp()
        audio.finishPlaying()
        await pass(0.3)
    }

    /// How many chunks of the model's voice reached the speaker.
    var played: Int { audio.log.filter { $0.hasPrefix("play") }.count }

    /// The phases the display went through, each once.
    var phases: [AgentPhase] {
        statuses.all.map(\.phase).reduce(into: []) { out, phase in if out.last != phase { out.append(phase) } }
    }
}
