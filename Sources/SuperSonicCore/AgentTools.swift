// The tools the voice model gets. Few, with JSON-object arguments: a voice
// model chooses better among few tools, and with command-line arguments it
// dropped a closing quote about one call in eight.
import Foundation
import SuperSonicTypes

public enum AgentTools {
    public static let all: [ToolSpec] = [see, click, type, press, scroll, open, look]

    /// Which app a step is for. The tool brings it to the front and checks it came before it
    /// acts: the model sends steps ahead of their results, and without this a step lands in
    /// whatever is in front (seen live: a shell command typed into Safari's address bar).
    static let app: JSONValue = [
        "type": "string",
        "description": "The app this is for, only when the user names it (\"Terminal\", \"Safari\"). It is brought to the front first. Leave out for the app in front.",
    ]

    public static let see = ToolSpec(
        name: "see",
        description: "Read the screen: the app and window in front and the things in it (buttons, fields, links, text), each with a handle such as e12. Instant.",
        schema: [
            "type": "object",
            "properties": ["app": app],
        ]
    )

    public static let click = ToolSpec(
        name: "click",
        description: "Press something on screen: a button, link, tab, menu item, row or checkbox.",
        schema: [
            "type": "object",
            "properties": [
                "target": [
                    "type": "string",
                    "description": "The one thing to press, in a few words (\"Send button\", \"second result\", \"Downloads in the sidebar\"), or a handle from see (\"e12\").",
                ],
                "targets": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": "Several things to press one after the other, in order, all in this one call: the keys of a sum, say (\"1\", \"2\", \"plus\", \"3\", \"0\", \"equals\"). Use this instead of one click call for each.",
                ],
                "double": [
                    "type": "boolean",
                    "description": "True to double-click, for opening a file or folder.",
                ],
                "app": app,
            ],
        ]
    )

    public static let type = ToolSpec(
        name: "type",
        description: "Type text into a field, or where the cursor is.",
        schema: [
            "type": "object",
            "properties": [
                "text": [
                    "type": "string",
                    "description": "The text exactly as it should appear on screen.",
                ],
                "into": [
                    "type": "string",
                    "description": "The field to type in (\"search field\", \"message field\"). Leave out only to type where the cursor already is.",
                ],
                "submit": [
                    "type": "boolean",
                    "description": "True to press Return after typing. Only when the user asked to search, go, enter or send.",
                ],
                "replace": [
                    "type": "boolean",
                    "description": "True to put this text in place of what you typed into the field before: for rewriting a draft. Leave out to add to what is there.",
                ],
                "app": app,
            ],
            "required": ["text"],
        ]
    )

    public static let press = ToolSpec(
        name: "press",
        description: "Press a key or a keyboard shortcut.",
        schema: [
            "type": "object",
            "properties": [
                "keys": [
                    "type": "string",
                    "description": "One key or shortcut: \"return\", \"escape\", \"tab\", \"cmd+w\", \"cmd+shift+t\".",
                ],
                "app": app,
            ],
            "required": ["keys"],
        ]
    )

    public static let scroll = ToolSpec(
        name: "scroll",
        description: "Scroll the window in front.",
        schema: [
            "type": "object",
            "properties": [
                "direction": [
                    "type": "string",
                    "enum": ["down", "up", "left", "right"],
                ],
                "amount": [
                    "type": "string",
                    "enum": ["little", "page", "end"],
                    "description": "How far: a little, a page (the default), or all the way to the end.",
                ],
                "app": app,
            ],
            "required": ["direction"],
        ]
    )

    public static let open = ToolSpec(
        name: "open",
        description: "Open an app, or a web address in the browser.",
        schema: [
            "type": "object",
            "properties": [
                "name": [
                    "type": "string",
                    "description": "An app name (\"Safari\", \"TextEdit\") or a web address (\"example.com\").",
                ],
            ],
            "required": ["name"],
        ]
    )

    public static let look = ToolSpec(
        name: "look",
        description: "Ask a vision model a question about a picture of the screen. Slower than see: only for what see cannot tell, such as pictures, colours and charts.",
        schema: [
            "type": "object",
            "properties": [
                "question": [
                    "type": "string",
                    "description": "The question to answer from the picture.",
                ],
            ],
            "required": ["question"],
        ]
    )
}
