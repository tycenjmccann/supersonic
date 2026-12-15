// Where the time goes in each turn: from the end of the user's speech to the
// first tool call, how long each tool ran, and from a tool's result to the
// model's first sound. Tool round trips are where time is won or lost.
import Foundation

public struct ToolTiming: Sendable, Equatable {
    public var name: String
    /// Seconds the tool ran on this Mac.
    public var ran: Double
    /// Seconds from sending its result to the model's next sound, when the model spoke next.
    public var resultToAudio: Double?
    /// Seconds from sending its result to the model's next tool call, when it called another.
    public var resultToNextCall: Double?

    public init(name: String, ran: Double, resultToAudio: Double? = nil, resultToNextCall: Double? = nil) {
        self.name = name
        self.ran = ran
        self.resultToAudio = resultToAudio
        self.resultToNextCall = resultToNextCall
    }
}

public struct TurnTiming: Sendable, Equatable {
    /// What the user said or typed.
    public var heard = ""
    public var typed = false
    /// Seconds from the end of speech (or from the typed text) to each of these.
    public var toTranscript: Double?
    public var toFirstToolCall: Double?
    public var toFirstAudio: Double?
    public var toTurnEnd: Double?
    public var tools: [ToolTiming] = []

    public init() {}

    /// One line per turn, for the command line and the logs.
    public static func table(_ turns: [TurnTiming]) -> String {
        func s(_ value: Double?) -> String { value.map { String(format: "%5.2f s", $0) } ?? "    -  " }
        var lines = ["turn  transcript  tool call  first audio  turn end   tools (ran, then to next sound or call)   heard"]
        for (index, turn) in turns.enumerated() {
            let tools = turn.tools.map { tool -> String in
                let next = tool.resultToAudio.map { String(format: "audio %.2f", $0) } ?? tool.resultToNextCall.map { String(format: "call %.2f", $0) } ?? "-"
                return String(format: "%@ %.2f > %@", tool.name, tool.ran, next)
            }.joined(separator: ", ")
            let heard = (turn.typed ? "(typed) " : "") + turn.heard
            lines.append(
                String(format: "%-4d  %@     %@    %@      %@    %@   %@", index + 1, s(turn.toTranscript), s(turn.toFirstToolCall),
                       s(turn.toFirstAudio), s(turn.toTurnEnd), tools.isEmpty ? "-" : tools, String(heard.prefix(60))))
        }
        return lines.joined(separator: "\n")
    }
}

/// Builds the timings as events arrive. Not thread-safe: the session guards it.
struct TimingLog {
    private(set) var turns: [TurnTiming] = []
    private var start: Double?
    private var lastResultAt: Double?
    private var open = false

    /// The user stopped talking, or typed something: a turn begins.
    mutating func begin(at time: Double, typed: Bool, heard: String = "") {
        var turn = TurnTiming()
        turn.typed = typed
        turn.heard = heard
        turns.append(turn)
        start = time
        lastResultAt = nil
        open = true
    }

    mutating func transcript(_ text: String, at time: Double) {
        // A transcript with no "stopped talking" before it still starts a turn.
        if !open || turns.last?.toTranscript != nil || turns.last?.typed == true { begin(at: time, typed: false) }
        turns[turns.count - 1].heard = text
        turns[turns.count - 1].toTranscript = time - (start ?? time)
    }

    mutating func toolCalled(at time: Double) {
        guard open, let start else { return }
        if turns[turns.count - 1].toFirstToolCall == nil { turns[turns.count - 1].toFirstToolCall = time - start }
        if let lastResultAt, let last = turns[turns.count - 1].tools.indices.last, turns[turns.count - 1].tools[last].resultToAudio == nil {
            turns[turns.count - 1].tools[last].resultToNextCall = time - lastResultAt
        }
    }

    mutating func toolFinished(_ name: String, ran: Double, resultAt time: Double) {
        guard open else { return }
        turns[turns.count - 1].tools.append(ToolTiming(name: name, ran: ran))
        lastResultAt = time
    }

    mutating func audio(at time: Double) {
        guard open, let start else { return }
        if turns[turns.count - 1].toFirstAudio == nil { turns[turns.count - 1].toFirstAudio = time - start }
        if let lastResultAt, let last = turns[turns.count - 1].tools.indices.last,
            turns[turns.count - 1].tools[last].resultToAudio == nil, turns[turns.count - 1].tools[last].resultToNextCall == nil
        {
            turns[turns.count - 1].tools[last].resultToAudio = time - lastResultAt
        }
    }

    mutating func turnEnded(at time: Double) {
        guard open, let start else { return }
        turns[turns.count - 1].toTurnEnd = time - start
    }
}
