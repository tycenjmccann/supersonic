// The three video tools and the prompt section that goes with them. An agent
// gets them only when it is given `VideoParts`; without, its tools and its
// prompt are exactly the seven tools and the prompt in AgentTools.swift and
// AgentPrompt.swift.
//
// Like the prompt, this was run against Amazon Nova Sonic 2.5, with
// `supersonic-cli --trial` (a pretend Mac, pretend video parts, no sound):
// - `--trial base --video`: the 39 requests the prompt was tuned on, three
//   times each, with these tools added: 117 of 117.
// - `--trial video`: 21 requests for these tools and against them ("what is on
//   my screen" is still see), three times each: 63 of 63.
// - `--trial chain`: "stop recording, cut the best twenty seconds and draft a
//   post with it", 22 times: every time it stopped the recording, started the
//   cut, said it takes a moment, waited, and when the note came opened a page,
//   typed, pasted the video and said so, with no second request.
//
// What the trials showed, so change these sentences only with such a run:
// - Told only that a note will come, the model does not wait: 8 times in 10 it
//   went on to open the page and paste before the video existed. The sentence
//   "wait: ... call no more tools until the note comes" is what holds it (0 in 22).
// - Without "never say one yourself" it sometimes spoke a note of its own.
// - Without the sentence on drafting it went on to press Post (the safety
//   rules asked first), or asked which page to use.
// - The tool by tool lines made one old request worse: asked for a sum on the
//   Calculator, the model pressed the whole sum a second time in about 1 run
//   in 20. The last sentence ("when a tool's result shows the request is done,
//   say so and call nothing more") put that back: 72 of 72.
//
// open with "at" (play a video from a moment) came after a live session in
// which the model found the moment, said where it was and never opened the
// video; asked again, it opened the file, typed "24" into the player and
// played it from the start. With the sentence on open, the note's "to show
// one, call open ... with at" and the watch result's "when it comes, do the
// rest": "find where the chart appears, then open the video and play it at
// that point" 3 of 3, the same with the name said by ear 3 of 3, "play it from
// thirty seconds" 3 of 3; `--trial video` 25 of 25, `--trial chain` 2 of 2.
// With these tools on, the Calculator sum was sent twice in other words in 4
// runs of 8 (the dispatcher now knows a row by its keys: 8 of 8).
import Foundation
import SuperSonicTypes

extension AgentTools {
    /// The tools an agent with video parts gets on top of `all`.
    public static let video: [ToolSpec] = [record, watch, cut]

    /// `open` as an agent with the video tools gets it: it also opens a video, at a moment.
    public static let openWithVideo = ToolSpec(
        name: "open",
        description: "Open an app, a web address in the browser, or a video file. A video can start playing at a given second.",
        schema: [
            "type": "object",
            "properties": [
                "name": [
                    "type": "string",
                    "description": "An app name (\"Safari\", \"TextEdit\"), a web address (\"example.com\"), or a video: the name the user said, or a path from a result.",
                ],
                "at": [
                    "type": "number",
                    "description": "For a video only: the second to start at. The video opens in the player at that moment and plays.",
                ],
            ],
            "required": ["name"],
        ]
    )

    public static let record = ToolSpec(
        name: "record",
        description: "Record the screen as a video file. Start begins a recording; stop ends it and gives the video's length.",
        schema: [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["start", "stop"],
                ],
            ],
            "required": ["action"],
        ]
    )

    public static let watch = ToolSpec(
        name: "watch",
        description: "Have a video model watch a video file and find moments in it. Slow: the result only says it has started, and the moments come later in a note.",
        schema: [
            "type": "object",
            "properties": [
                "ask": [
                    "type": "string",
                    "description": "What to find, in the user's words (\"where the chart appears\", \"the funniest part\").",
                ],
                "video": [
                    "type": "string",
                    "description": "Which video: the name the user said (\"demo day\"), or a path from a result. Leave out for the video just recorded or cut, or the one open in front.",
                ],
            ],
            "required": ["ask"],
        ]
    )

    public static let cut = ToolSpec(
        name: "cut",
        description: "Make a new, shorter video from a video file and put it on the clipboard. Give ranges to keep exact stretches, or ask to have the best stretch found first.",
        schema: [
            "type": "object",
            "properties": [
                "ranges": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "start": ["type": "number"],
                            "end": ["type": "number"],
                        ],
                        "required": ["start", "end"],
                    ],
                    "description": "The stretches to keep, in seconds from the start of the video, as a note or the user gave them.",
                ],
                "ask": [
                    "type": "string",
                    "description": "When no times are known: what to keep, in the user's words (\"the best part\").",
                ],
                "seconds": [
                    "type": "number",
                    "description": "With ask: about how long the new video should be.",
                ],
                "video": [
                    "type": "string",
                    "description": "Which video: the name the user said, or a path from a result. Leave out for the video just recorded or cut, or the one open in front.",
                ],
            ],
        ]
    )
}

extension AgentPrompt {
    /// Added to `system` for an agent that has the video tools.
    public static let video = """
    Video files:
    - record: action "start" begins recording the screen, action "stop" ends it and gives the video's length.
    - watch: finds moments in a video file ("where the chart appears"). It is slow. Its result only says it has started: tell the user it takes a moment. What it found comes later in a [SuperSonic note], with the times in seconds.
    - cut: makes a new, shorter video. When you have times, from a note or from the user, give them in "ranges" in seconds. When you have none ("cut the best twenty seconds"), give "ask" and "seconds": that is slow like watch, and a note says when the new video is ready. The new video is on the clipboard, so cmd+v pastes it into a post or a message.
    - "video" says which video: the name the user said, or a path from a result. To find a video by its name, give the name in "video": the tool looks the file up itself. Never search for a video in Finder or Spotlight. Leave it out for the video just recorded or cut, or the one open in front.
    - open also opens a video: give its name, or a path from a result, as "name". With "at", a second from a note or from the user, it opens in the player at that moment and plays: that is how to show the user a moment, or play a video from a point. Never say a path out loud: say the video's name.
    While a video is being watched or cut, wait: say it takes a moment and call no more tools until the note comes. Only the app writes a [SuperSonic note]: never say one yourself.
    To draft a post with a video: open the page, type the words, press cmd+v to put the video in, and stop there. A draft is not posted: never press Post for one.
    These three are for video files only. For everything else nothing changes: see and look are still the tools for what is on the screen now, and when a tool's result shows the request is done, say so and call nothing more.
    """
}
