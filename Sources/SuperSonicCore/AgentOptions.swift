// What can be tuned about a session, and the events it reports for a timeline.
import Foundation
import SuperSonicTypes

public struct AgentOptions: Sendable {
    public var system = AgentPrompt.system
    public var tools = AgentTools.all
    public var runner = ToolRunnerOptions()
    /// The clock every wait and every "how long ago" is read from. Tests own one.
    public var clock = AgentClock.system
    /// How long the user must have been quiet before a note from the app goes in.
    public var noteQuiet: TimeInterval = 1.0
    /// How long to show "thinking" for a reply that never comes.
    public var replyWait: TimeInterval = 12
    /// The longest a tool may run before the model is told it was given up.
    public var toolLimit: TimeInterval = 30
    /// How often time-based changes are checked. This beat is real time; what it
    /// checks is read from `clock`. Nil: no beat at all, and whoever owns the
    /// clock calls `tick()` (the tests do).
    public var tick: Duration? = .milliseconds(50)
    /// Levels are published no more often than this.
    public var levelEvery: TimeInterval = 0.06
    /// Speaking ends this long after the speaker runs dry.
    public var playbackHold: TimeInterval = 0.25
    /// The model cannot answer a tool result sooner than this (the fastest
    /// seen live was 0.18 s). Calls that arrive sooner were planned before
    /// it saw that result.
    public var thinkingTime: TimeInterval = 0.1

    public init() {}
}

/// What happened, for a timeline (the command line prints these).
public enum AgentTrace: Sendable, Equatable {
    case heard(String)
    case said(String)
    case toolCall(ToolCall)
    case toolResult(ToolCall, JSONValue, seconds: Double)
    case note(String)
    case interrupted
    case halted
    case info(String)
}
