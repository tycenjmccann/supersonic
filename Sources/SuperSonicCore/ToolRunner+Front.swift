// Which app a call is for.
//
// The voice model cannot see the screen and sends steps ahead of their
// results, so a step lands in whatever app happens to be in front. Seen live:
// asked to open a terminal and a browser, then to go to a folder "in the
// terminal", it pressed cmd+n and typed the shell command with Safari in
// front, twice. So a call may name its app. The tool then looks at what is in
// front, brings the named app forward when it is another one, checks that it
// came, and only then acts. If it did not come, nothing is done.
import Foundation
import SuperSonicTypes

extension ToolRunner {
    /// The tools whose call may say which app it is for.
    static let takesApp: Set<String> = ["see", "click", "type", "press", "scroll"]

    enum Fronted {
        /// The app named is in front already, or none was named.
        case asItWas
        /// It was brought to the front: its name, for the result.
        case brought(String)
        /// It could not be. Nothing was done; this is the answer for the voice model.
        case reply(JSONValue)
    }

    /// A window read this session: which app it belongs to and what it was called.
    struct SeenWindow {
        let app: String
        let bundleID: String
        let title: String
    }

    func bringForward(_ arguments: JSONValue) async throws -> Fronted {
        guard let raw = Self.text(arguments, "app") else { return .asItWas }
        let said = VideoWords.unmarked(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return .asItWas }
        let before = await screen()
        let target: String
        switch Self.whichApp(said, front: before, seen: seenWindows) {
        case .front: return .asItWas
        case .open(let name): target = name
        case .unknown(let why):
            return .reply(Reply.fail("\(why) Nothing was done. \(ScreenWords.front(before)) Leave app out to act there, or call open first."))
        }
        try await beforeActing()
        report("Bringing \(ScreenWords.clean(target, limit: 40)) to the front", acting: true)
        dropCache()
        let resolved: String
        do {
            resolved = try await mac.open(app: target)
        } catch let error as MacControlError {
            return .reply(Reply.fail("\(ScreenWords.clean(error.description, limit: 160)) Nothing was done. \(ScreenWords.front(before))"))
        }
        noteActed()
        let after = await waitForFront(before) { Self.isApp(resolved, $0) }
        guard Self.isApp(resolved, after) else {
            return .reply(Reply.fail(
                "\(ScreenWords.clean(resolved, limit: 40)) did not come to the front, so nothing was done. \(ScreenWords.front(after))"))
        }
        return .brought(resolved)
    }

    /// The result of a call that first brought its app forward says so.
    static func noting(brought app: String, in result: JSONValue) -> JSONValue {
        guard case .object(var fields) = result else { return result }
        let note = "Brought \(ScreenWords.data(app, limit: 40)) to the front first."
        if case .string(let did)? = fields["did"] {
            fields["did"] = .string(note + " " + did)
        } else {
            fields["first"] = .string(note)
        }
        return .object(fields)
    }

    /// Every window read is remembered by its app, newest title last: "the X post" is
    /// then known to be a page in Chrome when Terminal is in front.
    func remember(_ snapshot: ScreenSnapshot) {
        guard !snapshot.app.isEmpty else { return }
        seenWindows.removeAll { $0.app == snapshot.app }
        seenWindows.append(SeenWindow(app: snapshot.app, bundleID: snapshot.bundleID, title: snapshot.windowTitle))
        if seenWindows.count > 12 { seenWindows.removeFirst(seenWindows.count - 12) }
    }

    // MARK: - Decisions (no Mac)

    enum Which: Equatable {
        /// It is the app in front.
        case front
        /// Bring this app forward.
        case open(String)
        /// Nothing here goes by that name: why, in a sentence.
        case unknown(String)
    }

    /// Which app the words mean, given what is in front and the windows read so far.
    static func whichApp(_ said: String, front: ScreenSnapshot, seen: [SeenWindow]) -> Which {
        let words = appWords(said)
        guard !words.isEmpty else { return .front }
        if sameApp(words, front.app) { return .front }
        // Claude Code is not an app: it runs in a terminal. So does "the shell".
        if terminalWords.contains(words) {
            if terminals.contains(front.bundleID) { return .front }
            return .open(seen.last { terminals.contains($0.bundleID) }?.app ?? "Terminal")
        }
        if words.isSubset(of: browserWords) {
            if browsers.contains(front.bundleID) { return .front }
            guard let browser = seen.last(where: { browsers.contains($0.bundleID) }) else {
                return .unknown("No browser has been opened yet.")
            }
            return .open(browser.app)
        }
        // An app read earlier this session, by its name.
        if let known = seen.last(where: { sameApp(words, $0.app) }) { return .open(known.app) }
        // A page is named by its site ("x.com", "tldraw", "the X post"): the browser that shows it.
        if browsers.contains(front.bundleID), words.isSubset(of: titleWords(front.windowTitle)) { return .front }
        if let page = seen.last(where: { browsers.contains($0.bundleID) && words.isSubset(of: titleWords($0.title)) }) { return .open(page.app) }
        if said.contains("."), !said.contains(" ") {
            return .unknown("No window read so far shows \(ScreenWords.clean(said, limit: 60)).")
        }
        // An app not used yet this session: open finds it by name, or says there is none.
        return .open(said)
    }

    /// Whether the app in front is the one that was opened by this name. The name on its
    /// window can be a little longer or shorter than the name it is opened by (iTerm, iTerm2).
    static func isApp(_ name: String, _ screen: ScreenSnapshot) -> Bool {
        if sameApp(appWords(name), screen.app) { return true }
        let opened = name.lowercased(), front = screen.app.lowercased()
        return min(opened.count, front.count) >= 4 && (front.contains(opened) || opened.contains(front))
    }

    /// "Chrome" is Google Chrome and "the Terminal app" is Terminal, but "X" is not Xcode: whole words only.
    static func sameApp(_ words: Set<String>, _ app: String) -> Bool {
        let name = Set(app.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard !words.isEmpty, !name.isEmpty else { return false }
        return words.isSubset(of: name) || name.isSubset(of: words)
    }

    /// The words that say which app, without the filler around them. A web address gives its site's name.
    static func appWords(_ said: String) -> Set<String> {
        var text = said.lowercased()
        if text.contains("."), !text.contains(" ") {
            // "https://www.x.com/home" is the site x.
            if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
            text = String(text.split(separator: "/").first ?? "")
            let labels = text.split(separator: ".").map(String.init).filter { $0 != "www" }
            return Set(labels.dropLast().isEmpty ? labels : Array(labels.dropLast()))
        }
        return Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(filler)
    }

    static func titleWords(_ title: String) -> Set<String> {
        Set(title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private static let filler: Set<String> = ["the", "a", "my", "app", "application", "window", "page", "site", "website", "tab", "post", "draft", "in", "on"]
    private static let browserWords: Set<String> = ["browser", "web"]
    private static let terminalWords: Set<Set<String>> = [
        ["claude", "code"], ["cloud", "code"], ["claude"], ["shell"], ["command", "line"], ["terminal"], ["console"],
    ]
    /// Apps that are a shell in a window.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
    ]
}
