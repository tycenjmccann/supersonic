// One dispatcher wired to a recording Mac and a clock the test owns, for the tool tests.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

struct ToolRig {
    let clock = TestClock()
    let mac: FakeMac
    let sight = FakeSight()
    let gate: SafetyGate
    let progress = Box<ToolProgress>()
    let runner: ToolRunner

    init(_ screen: ScreenSnapshot, options: ToolRunnerOptions = .instant, video: VideoParts? = nil) {
        mac = FakeMac(screen, clock: clock)
        gate = SafetyGate(clock: clock.agentClock)
        let progress = self.progress
        runner = ToolRunner(mac: mac, sight: sight, gate: gate, options: options, video: video, onProgress: { progress.add($0) })
        gate.userSpoke("the request")
    }

    func run(_ name: String, _ arguments: JSONValue = [:]) async -> JSONValue { await runner.run(call(name, arguments)) }
}
