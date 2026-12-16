// What can be tuned about a session, and the events it reports for a timeline.
import Foundation
import SuperSonicTypes

public struct AgentOptions: Sendable {
    public var system = AgentPrompt.system
    public var tools = AgentTools.all
    /// What an agent with video parts gets on top: a prompt section and three tools.
    public var videoSystem = AgentPrompt.video
    public var videoTools = AgentTools.video
    /// Added for an agent that can draw.
    public var drawSystem = AgentPrompt.drawing
    public var drawTools = [AgentTools.draw]
    /// The longest a drawing may take before the model is told it was given up.
    public var drawLimit: TimeInterval = 75
    /// The user's own notes about their Mac. They go last, after everything shipped.
    public var notes = ""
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
    /// The speaker may still be playing this long after the last of the model's voice
    /// arrived (voice arrives faster than it is spoken). Past it, the speaker is taken to
    /// have stopped without saying so: it is emptied, so that what waits to be said can be.
    public var speakerPatience: TimeInterval = 45
    /// Speaking ends this long after the speaker runs dry.
    public var playbackHold: TimeInterval = 0.25
    /// The model cannot answer a tool result sooner than this (the fastest
    /// seen live was 0.18 s). Calls that arrive sooner were planned before
    /// it saw that result.
    public var thinkingTime: TimeInterval = 0.1

    public init() {}

    /// The prompt and the tools as the voice model gets them. Without video
    /// parts they are `system` and `tools`, unchanged.
    public func spec(video: Bool, drawing: Bool = false) -> (system: String, tools: [ToolSpec]) {
        var shipped = system
        var all = tools
        if video {
            shipped += "\n\n" + videoSystem
            // With video parts, open also takes a video and a moment to start it at.
            all = all.map { $0.name == AgentTools.open.name && $0 == AgentTools.open ? AgentTools.openWithVideo : $0 } + videoTools
        }
        if drawing {
            shipped += "\n\n" + drawSystem
            all += drawTools
        }
        return (AgentPrompt.adding(notes: notes, to: shipped), all)
    }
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
