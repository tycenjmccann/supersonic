// The app's own checks: `SuperSonic --selftest`.
//
// The app is an executable target and the package has no test target for
// it, so its tests live in the binary. They exercise the plain types in
// Model/ and the two objects with real behaviour (OnboardingModel and
// AgentDriver) against stand-ins. Nothing is stored, shown or asked for.
import Foundation

struct TestLog {
    private(set) var passed = 0
    private(set) var failures: [String] = []
    private var group = ""

    mutating func group(_ name: String) { group = name }

    mutating func check(_ ok: Bool, _ what: String, file: StaticString = #fileID, line: UInt = #line) {
        if ok {
            passed += 1
        } else {
            failures.append("[\(group)] \(what)  (\(file):\(line))")
        }
    }

    mutating func equal<T: Equatable>(_ got: T, _ want: T, _ what: String, file: StaticString = #fileID, line: UInt = #line) {
        if got == want {
            passed += 1
        } else {
            failures.append("[\(group)] \(what): got \(got), wanted \(want)  (\(file):\(line))")
        }
    }
}

@MainActor
enum SelfTest {
    /// Runs everything. Returns the process exit code: 0 when every check passed.
    static func run() -> Int32 {
        var log = TestLog()
        hotkeys(&log)
        doubleTap(&log)
        levels(&log)
        display(&log)
        pacing(&log)
        steadiness(&log)
        menu(&log)
        launchModes(&log)
        commandText(&log)
        screens(&log)
        placement(&log)
        mouse(&log)
        linger(&log)
        catalog(&log)
        settings(&log)
        onboardingFlow(&log)
        onboardingModel(&log)
        driver(&log)
        sessionLogFormat(&log)
        sessionLogOnDisk(&log)
        silentAudio(&log)
        for failure in log.failures { print("FAIL \(failure)") }
        print("\(log.passed) passed, \(log.failures.count) failed")
        return log.failures.isEmpty ? 0 : 1
    }
}
