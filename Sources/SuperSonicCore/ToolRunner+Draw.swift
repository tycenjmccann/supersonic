// The draw tool: a model on Amazon Bedrock decides the strokes of a simple
// line drawing, and the pointer is dragged along them in the drawing app in
// front. The voice model only names the subject: it cannot write coordinates.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension AgentTools {
    public static let draw = ToolSpec(
        name: "draw",
        description: "Draw a simple line drawing with the mouse in the drawing app in front: a whiteboard such as tldraw or Excalidraw, or Freeform. Takes about fifteen seconds.",
        schema: [
            "type": "object",
            "properties": [
                "subject": [
                    "type": "string",
                    "description": "What to draw, in a few words (\"a cat\", \"a house with a tree\").",
                ],
            ],
            "required": ["subject"],
        ]
    )
}

extension AgentPrompt {
    /// Added to `system` for an agent that can draw.
    public static let drawing = """
    Drawing:
    - draw: draws a simple line drawing of "subject" with the mouse, in the drawing app in front. It takes about fifteen seconds and its result says when it is done. It needs a drawing app in front: if there is none, open tldraw.com first, wait for its result, then call draw. Call draw once for each thing asked for.
    """
}

extension ToolRunner {
    /// The part of a window a drawing goes in. Whiteboard apps keep their tools along
    /// the edges (a toolbar above or below, a panel of colours at one side): stay well inside.
    static func canvas(in window: CGRect) -> CGRect {
        window.insetBy(dx: window.width * 0.2, dy: window.height * 0.2)
    }

    /// The key that chooses the pen in the whiteboard in front, where it is known.
    /// Without the pen, a drag selects or moves things instead of drawing.
    static func penKey(for screen: ScreenSnapshot) -> String? {
        let title = screen.windowTitle.lowercased()
        if title.contains("tldraw") { return "d" }
        if title.contains("excalidraw") { return "p" }
        return nil
    }

    func draw(_ arguments: JSONValue, _ parts: DrawParts) async throws -> JSONValue {
        guard let subject = Self.text(arguments, "subject", "what", "of"), !subject.isEmpty else {
            return Reply.fail("draw needs a subject: what to draw.")
        }
        let before = await freshScreen(keep: false)
        guard before.windowFrame.width >= 300, before.windowFrame.height >= 300 else {
            return Reply.fail("There is no window in front big enough to draw in. Open a drawing app first, such as tldraw.com.")
        }
        let name = ScreenWords.clean(subject, limit: 60)
        let canvas = Self.canvas(in: before.windowFrame)
        report("Thinking how to draw \(name)")
        let strokes = try await parts.artist.strokes(for: name, in: canvas)
        guard !strokes.isEmpty else { return Reply.fail("No drawing came back for that. Try naming something simpler.") }
        try await beforeActing()
        report("Drawing \(name)", target: canvas, acting: true)
        dropCache()
        if let key = Self.penKey(for: before) {
            try await mac.key(key)
            await clock.sleep(for: options.settle)
        }
        try checkStop()
        try await parts.hand.draw(strokes)
        noteActed()
        let after = await settle(from: before)
        let lines = strokes.count == 1 ? "one line" : "\(strokes.count) lines"
        return done("Drew \(ScreenWords.data(name, limit: 60)) in \(lines), in the window in front. It cannot be seen in words: use look if the user asks how it came out.",
                    before: before, after: after)
    }
}
