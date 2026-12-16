// What goes into and comes out of the dispatcher: its settings, where a call
// sits in a burst, what it reports while working, and the shapes of a result.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// What the dispatcher is doing right now, for the on-screen display.
public struct ToolProgress: Sendable, Equatable {
    /// A few words: "Clicking Send".
    public var doing: String
    /// The thing being acted on, in screen points.
    public var target: CGRect?
    /// True while it operates the Mac, false while it only reads or looks.
    public var acting: Bool

    public init(doing: String, target: CGRect? = nil, acting: Bool = false) {
        self.doing = doing
        self.target = target
        self.acting = acting
    }
}

public struct ToolRunnerOptions: Sendable {
    /// Wait after an action before reading what changed.
    public var settle: Duration = .milliseconds(120)
    /// A second wait when nothing had changed yet.
    public var settleAgain: Duration = .milliseconds(150)
    /// After Return in a text area (a terminal): how often to look again, how many times
    /// before a screen that holds still is believed, and how many times at most. A command
    /// answers later than a button, and a program's question can take a second to appear.
    public var stillPoll: Duration = .milliseconds(200)
    public var stillLeast = 3
    public var stillTries = 7
    /// The longest wait for an app or page to come to the front.
    public var openWait: Duration = .milliseconds(2500)
    /// How long a snapshot may be reused when nothing has acted.
    public var cacheLife: TimeInterval = 3
    /// The user's hands must be still this long before acting,
    public var handsStill: TimeInterval = 0.5
    /// and acting gives up after waiting this long for that.
    public var handsWait: TimeInterval = 4
    /// The pause between two presses of one click call.
    public var betweenPresses: TimeInterval = 0.05
    /// How often to look again while waiting for the user's hands.
    public var handsPoll: TimeInterval = 0.05
    /// The longest wait for the vision model.
    public var sightTimeout: Duration = .seconds(15)
    /// Wait before reading again a screen that came back empty.
    public var emptyRetry: Duration = .milliseconds(150)
    /// Characters of screen text `see` may return.
    public var seeBudget = 2600
    /// Characters of "what is new on screen" an action's result may carry.
    public var newsBudget = 1200
    /// The same call again within this long, after the user restated the request, is not done twice.
    public var repeatWindow: TimeInterval = 8
    /// A burst that starts at a later step of the burst before, this soon after an earlier
    /// step's result went out, is that burst's steps sent again (the model answers a result in
    /// 0.2 to 0.8 s; seen live: 0.78 s).
    public var echoWindow: TimeInterval = 1.5
    /// The longest a background video job may run before it is given up.
    public var videoLimit: Duration = .seconds(600)
    /// The most moments one watch brings back.
    public var momentsAtMost = 3

    public init() {}

    /// No settling pauses. The waits that mean something (hands, an app coming
    /// to the front) keep their lengths: on a clock the test owns they cost nothing.
    public static var instant: ToolRunnerOptions {
        var options = ToolRunnerOptions()
        options.settle = .zero
        options.settleAgain = .zero
        options.emptyRetry = .zero
        options.stillPoll = .zero
        options.betweenPresses = 0
        return options
    }
}

/// Where a call sits among the calls the voice model sent together. The
/// model often sends a whole plan at once (seven, plus, five, equals); the
/// session tells the dispatcher which calls came as one burst.
public struct CallContext: Sendable, Equatable {
    /// Calls that arrived together share a number.
    public var batch = 0
    /// This call's place in its burst, from 0, and how many calls the burst has.
    public var index = 0
    public var size = 1
    /// True when the burst was sent before the model could have seen the
    /// results of its earlier calls: it arrived while they were still
    /// running, or sooner after the last result than the model can think.
    public var stale = false
    /// True when more calls are waiting behind this one.
    public var moreQueued = false

    public init(batch: Int = 0, index: Int = 0, size: Int = 1, stale: Bool = false, moreQueued: Bool = false) {
        self.batch = batch
        self.index = index
        self.size = size
        self.stale = stale
        self.moreQueued = moreQueued
    }
}

/// The shapes of a tool result. `ok` first; then one of `did`, `error`, `ask`,
/// `confirm`. All text is plain sentences the voice model may say.
enum Reply {
    static func ok(_ did: String, now: String = "") -> JSONValue {
        var fields: [String: JSONValue] = ["ok": true, "did": .string(did)]
        if !now.isEmpty { fields["now"] = .string(now) }
        return .object(fields)
    }

    static func fail(_ error: String) -> JSONValue { ["ok": false, "error": .string(error)] }

    static func ask(_ question: String) -> JSONValue { ["ok": false, "ask": .string(question)] }

    static func confirm(_ question: String, tool: String, did: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "ok": false,
            "confirm": .string("This needs the user's yes. Ask them: \(question) Call \(tool) again the same way only after they say yes."),
        ]
        if let did { fields["did"] = .string(did) }
        return .object(fields)
    }

    static let stopped: JSONValue = ["ok": false, "stopped": "The user pressed stop. Do nothing more and say nothing until they ask for something."]
    static let paused: JSONValue = [
        "ok": false, "paused": "The user is using the mouse or keyboard, so nothing was done. Ask if you should carry on.",
    ]
}

struct TimedOut: Error {}

/// Runs `work`, giving up after `limit`. The work must honour cancellation.
func withTimeout<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: limit)
            throw TimedOut()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimedOut() }
        return first
    }
}
