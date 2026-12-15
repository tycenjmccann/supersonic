// --fake: a whole session with no AWS and no Mac, to check the wiring of
// this tool itself. A scripted stand-in plays the voice model (it picks a
// tool from the first word of the request), a still screen plays the Mac.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// Plays the voice model: hears typed text (or any speech), calls one tool, says what the result said.
final class ScriptedVoice: VoiceSession, @unchecked Sendable {
    let events: AsyncStream<VoiceEvent>
    private let out: AsyncStream<VoiceEvent>.Continuation
    private let lock = NSLock()
    private var loud = 0
    private var quiet = 0
    private var calls = 0

    init() { (events, out) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .unbounded) }

    func start(system: String, tools: [ToolSpec]) async throws {}

    /// Speech is anything louder than silence, and it ends after 0.6 s of silence.
    func sendAudio(_ pcm: Data) {
        let isLoud = pcm.contains { $0 != 0 }
        let ended = lock.withLock { () -> Bool in
            if isLoud {
                if loud == 0 { out.yield(.userSpeaking(true)) }
                loud += 1
                quiet = 0
                return false
            }
            quiet += 1
            guard loud > 0, quiet > 18 else { return false }
            loud = 0
            return true
        }
        if ended {
            out.yield(.userSpeaking(false))
            out.yield(.userTranscript("what is on my screen"))
            ask(for: "what is on my screen")
        }
    }

    func sendText(_ text: String) async {
        if text.hasPrefix("[") {
            speak("Noted.")
        } else {
            ask(for: text)
        }
    }

    func sendToolResult(_ call: ToolCall, result: JSONValue) async {
        speak(result["did"]?.string ?? result["confirm"]?.string ?? result["error"]?.string ?? result["front"]?.string ?? "Done.")
    }

    func stop() async {
        out.yield(.closed(nil))
        out.finish()
    }

    private func ask(for request: String) {
        let words = request.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = words.count > 1 ? words[1] : ""
        let id = lock.withLock { () -> String in
            calls += 1
            return "fake-\(calls)"
        }
        let call: ToolCall
        switch words.first?.lowercased() ?? "" {
        case "open": call = ToolCall(id: id, name: "open", arguments: ["name": .string(rest)])
        case "click": call = ToolCall(id: id, name: "click", arguments: ["target": .string(rest)])
        case "type": call = ToolCall(id: id, name: "type", arguments: ["text": .string(rest)])
        case "press": call = ToolCall(id: id, name: "press", arguments: ["keys": .string(rest)])
        case "scroll": call = ToolCall(id: id, name: "scroll", arguments: ["direction": .string(rest.isEmpty ? "down" : rest)])
        case "look": call = ToolCall(id: id, name: "look", arguments: ["question": .string(request)])
        case "yes", "no", "hello", "thanks":
            speak("All right.")
            return
        default: call = ToolCall(id: id, name: "see", arguments: [:])
        }
        out.yield(.toolCall(call))
    }

    private func speak(_ sentence: String) {
        out.yield(.assistantText(sentence))
        // A third of a second of quiet "voice", in chunks as the service sends them.
        for _ in 0..<4 { out.yield(.audio(Data(count: Wav.rate / 12 * 2))) }
        out.yield(.turnComplete)
    }
}

/// A Mac with one unchanging window. What is done to it is printed.
struct StillMac: MacControlling {
    let say: @Sendable (String) -> Void

    var permissions: MacPermissions { MacPermissions(accessibility: true, screenRecording: true) }

    func snapshot() async -> ScreenSnapshot {
        func element(_ n: Int, _ role: String, _ label: String, _ y: CGFloat, type: Bool = false) -> ScreenElement {
            ScreenElement(id: "e\(n)", role: role, label: label, frame: CGRect(x: 120, y: y, width: 200, height: 24), canPress: !type, canType: type)
        }
        return ScreenSnapshot(
            app: "Directory", bundleID: "example.directory", pid: 1, windowTitle: "Directory", windowFrame: CGRect(x: 100, y: 100, width: 800, height: 500),
            elements: [element(1, "text field", "Search", 130, type: true), element(2, "button", "Search", 160), element(3, "button", "Jev Okafor", 200),
                       element(4, "button", "Jev Park", 230), element(5, "button", "Close", 400)])
    }
    func screenshot(windowOnly: Bool) async throws -> Screenshot {
        Screenshot(jpeg: Data(), pixelSize: CGSize(width: 1600, height: 1000), frame: CGRect(x: 100, y: 100, width: 800, height: 500))
    }
    func press(_ element: ScreenElement) async throws { say("pressed \(element.id) \(element.role) \(element.label)") }
    func focus(_ element: ScreenElement) async throws { say("cursor in \(element.id) \(element.role) \(element.label)") }
    func click(at point: CGPoint, count: Int, right: Bool) async throws { say("clicked at \(Int(point.x)),\(Int(point.y))") }
    func type(_ text: String) async throws { say("typed \"\(text)\"") }
    func key(_ combo: String) async throws { say("pressed \(combo)") }
    func scroll(dx: Int, dy: Int, at point: CGPoint?) async throws { say("scrolled \(dx),\(dy)") }
    func open(app name: String) async throws -> String {
        say("opened the app \(name)")
        return name
    }
    func open(url: URL) async throws { say("opened \(url.absoluteString)") }
}

struct CannedSight: Sight {
    func ask(_ question: String, about shot: Screenshot) async throws -> String { "The picture shows a small window with a list of names." }
    func point(at target: String, in shot: Screenshot) async throws -> CGPoint? { nil }
}
