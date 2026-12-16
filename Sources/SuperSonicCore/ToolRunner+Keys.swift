// The tools that need no target on screen: press, scroll, open and look; and
// how arguments are read.
import CoreGraphics
import Foundation
import SuperSonicTypes

extension ToolRunner {
    // MARK: - press

    func press(_ arguments: JSONValue) async throws -> JSONValue {
        guard let raw = Self.text(arguments, "keys", "key", "shortcut"), !raw.isEmpty else {
            return Reply.fail("press needs keys, such as return or cmd+w.")
        }
        guard let combos = KeyNames.sequence(raw), combos.count <= 6 else {
            return Reply.fail("\(ScreenWords.clean(raw, limit: 40)) is not a key. Use names such as return, escape, tab, cmd+w. To type words, use type.")
        }
        // A paste while this request's new video is still being cut would paste something else.
        if combos.contains("cmd+v"), let reply = nothingToPasteYet() { return reply }
        if let reply = alreadyAsked("keys|" + combos.joined(separator: ",")) { return reply }
        let before = await screen()
        if let reply = questionBlocks(before, typing: false, keys: combos) { return reply }
        var screenNow = before
        var pressed: [String] = []
        for combo in combos {
            if let reply = needsYes(SafetyRules.risk(key: combo, on: screenNow), key: "key|\(combo)|\(screenNow.bundleID)", tool: "press") {
                // Say what was already pressed, so the voice model does not press it twice.
                guard !pressed.isEmpty, case .object(var fields) = reply else { return reply }
                fields["did"] = .string("Pressed \(pressed.joined(separator: ", then ")). \(combo) was not pressed.")
                return .object(fields)
            }
            if combo == "return" || combo == "cmd+return" { heldText = nil }
            try await beforeActing()
            report("Pressing \(combo)", acting: true)
            dropCache()
            try await mac.key(combo)
            noteActed()
            pressed.append(combo)
            if combo != combos.last {
                await clock.sleep(for: options.settle)
                screenNow = await freshScreen(keep: false)
            }
        }
        questionAnswered()
        let answers = pressed.contains("return") && Self.inTextArea(nil, before)
        let after = answers ? await settleUntilStill(from: before) : await settle(from: before)
        return withQuestion(done("Pressed \(pressed.joined(separator: ", then ")).", before: before, after: after), on: after)
    }

    // MARK: - scroll

    func scroll(_ arguments: JSONValue) async throws -> JSONValue {
        let direction = (Self.text(arguments, "direction") ?? "down").lowercased()
        let amount = (Self.text(arguments, "amount") ?? "page").lowercased()
        let lines: Int
        let far: String
        switch amount {
        case let a where a.contains("little") || a.contains("bit") || a.contains("small"): (lines, far) = (4, "a little")
        case let a where a.contains("end") || a.contains("bottom") || a.contains("top") || a.contains("all"): (lines, far) = (400, "all the way")
        default: (lines, far) = (Int(amount).map { max(1, min($0, 400)) } ?? 14, "a page")
        }
        var dx = 0, dy = 0
        switch direction {
        case "down": dy = lines
        case "up": dy = -lines
        case "right": dx = lines
        case "left": dx = -lines
        default: return Reply.fail("scroll needs a direction: down, up, left or right.")
        }
        if let reply = alreadyAsked("scroll|\(dx),\(dy)") { return reply }
        let before = await screen()
        try await beforeActing()
        report("Scrolling \(direction)", acting: true)
        dropCache()
        // In the middle of the window in front, wherever the pointer happens to be.
        let window = before.windowFrame
        try await mac.scroll(dx: dx, dy: dy, at: window.isEmpty ? nil : CGPoint(x: window.midX, y: window.midY))
        noteActed()
        let after = await settle(from: before)
        let moved = Self.differs(before, after)
        return done("Scrolled \(direction) \(far).", before: before, after: after,
                    also: moved ? "" : "Nothing on screen seems to have moved: it may already be at the end.")
    }

    // MARK: - open

    func open(_ arguments: JSONValue) async throws -> JSONValue {
        // A moment to start a video at: "play it from there".
        let at = VideoWords.seconds(arguments["at"] ?? arguments["time"] ?? arguments["second"] ?? arguments["seconds"])
        let raw = Self.text(arguments, "name", "video", "app", "url", "address", "target") ?? ""
        guard !raw.isEmpty || (at != nil && video != nil) else {
            return Reply.fail("open needs the name of an app or a web address.")
        }
        // A path from a result may come back with the data marks it was given in.
        let name = VideoWords.unmarked(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if let reply = alreadyAsked("open|" + name.lowercased() + (at.map { "|at " + VideoWords.exact($0) } ?? "")) { return reply }
        let before = await screen()
        if let video, let chosen = await videoToOpen(name, at: at, video) {
            switch chosen {
            case .reply(let reply): return reply
            case .video(let file): return try await openVideo(file, at: at, video, before: before)
            }
        }
        switch OpenTarget(name) {
        case .refused(let why):
            return Reply.fail(why)
        case .web(let url):
            try await beforeActing()
            report("Opening \(url.host ?? name)", acting: true)
            dropCache()
            if Self.browsers.contains(before.bundleID) {
                // A browser is in front: the page opens in it, not in whichever
                // browser the Mac opens links with ("open Safari, then example.com").
                // In a new tab, unless the tab in front is an empty one.
                let emptyTab = !before.windowTitle.isEmpty && Self.emptyTabs.contains(before.windowTitle.lowercased())
                try await mac.key(emptyTab ? "cmd+l" : "cmd+t")
                await clock.sleep(for: options.settle)
                try checkStop()
                try await mac.type(url.absoluteString)
                // The address bar may have completed the address from history: drop what it added.
                try await mac.key("forwarddelete")
                try await mac.key("return")
            } else {
                try await mac.open(url: url)
            }
            noteActed()
            // The page is there when the window has its title: an empty tab's title, or the
            // browser's old tab still in front, is not it yet (seen live: the result came back
            // on the Start Page and the model pressed Return again).
            let after = await waitForFront(before) { screen in
                !Self.emptyTabs.contains(screen.windowTitle.lowercased()) && (screen.windowTitle != before.windowTitle || screen.app != before.app)
            }
            return done("Opened \(ScreenWords.clean(url.host ?? name, limit: 60)).", before: nil, after: after)
        case .folder(let url, let title):
            try await beforeActing()
            report("Opening \(title)", acting: true)
            dropCache()
            try await mac.open(url: url)
            noteActed()
            let after = await waitForFront(before) { $0.windowTitle != before.windowTitle || $0.app != before.app }
            return done("Opened the \(title) folder.", before: nil, after: after)
        case .video(let file):
            if let video { return try await openVideo(file, at: nil, video, before: before) }
            guard Self.isFile(file) else { return Reply.fail("There is no video at that path.") }
            try await beforeActing()
            report("Opening \(ScreenWords.clean(file.lastPathComponent, limit: 40))", acting: true)
            dropCache()
            try await mac.open(url: file)
            noteActed()
            let after = await waitForFront(before) { $0.windowTitle != before.windowTitle || $0.app != before.app }
            return done("Opened the video \(VideoWords.name(file)).", before: nil, after: after)
        case .app(let app):
            try await beforeActing()
            report("Opening \(ScreenWords.clean(app, limit: 40))", acting: true)
            dropCache()
            let resolved: String
            do {
                resolved = try await mac.open(app: app)
            } catch let error as MacControlError {
                // Not an app. "Open the nick robin video" is said like one: a video by that name opens instead.
                guard let video, VideoNames.words(in: VideoWords.nameWords(name)).count >= 2,
                      case .video(let file) = await whichVideo(["video": .string(name)], video, tool: "open")
                else { throw error }
                return try await openVideo(file, at: nil, video, before: before)
            }
            noteActed()
            let wanted = resolved.lowercased()
            let isIt: (ScreenSnapshot) -> Bool = { screen in
                let app = screen.app.lowercased()
                return !app.isEmpty && (app == wanted || app.contains(wanted) || wanted.contains(app))
            }
            // Already in front with a window: nothing to wait for.
            let after = isIt(before) && !before.elements.isEmpty ? before : await waitForFront(before, until: isIt)
            let inFront = isIt(after)
            if !inFront {
                return Reply.ok("Asked \(ScreenWords.clean(resolved, limit: 40)) to open, but it is not in front yet.", now: ScreenWords.front(after))
            }
            return done("Opened \(ScreenWords.clean(resolved, limit: 40)).", before: nil, after: after)
        }
    }

    /// Browsers that take an address typed after cmd+l or cmd+t.
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser", "com.brave.Browser",
        "com.microsoft.edgemac", "com.apple.SafariTechnologyPreview", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    /// What browsers call a tab with no page in it.
    static let emptyTabs: Set<String> = ["", "start page", "new tab", "untitled", "favorites", "favourites", "about:blank"]

    /// Poll until the front of the screen is what was asked for, or time is up.
    func waitForFront(_ before: ScreenSnapshot, until arrived: (ScreenSnapshot) -> Bool) async -> ScreenSnapshot {
        let deadline = clock.now() + options.openWait.asSeconds
        var after = await settle(from: nil)
        var last = (after.app, after.windowTitle)
        while clock.now() < deadline {
            // There, and the same twice running: a page that is still loading keeps changing its title.
            if arrived(after) {
                await clock.sleep(for: options.settleAgain)
                let again = await freshScreen(keep: false)
                if (again.app, again.windowTitle) == last { return again }
                after = again
                last = (again.app, again.windowTitle)
                continue
            }
            await clock.sleep(0.1)
            if gate.isHalted || Task.isCancelled { break }
            after = await freshScreen(keep: false)
            last = (after.app, after.windowTitle)
        }
        return after
    }

    // MARK: - look

    func look(_ arguments: JSONValue) async throws -> JSONValue {
        let question = Self.text(arguments, "question", "about", "query") ?? "What is on the screen?"
        guard mac.permissions.screenRecording else {
            return Reply.fail("SuperSonic cannot take a picture of the screen yet. The user must allow it in System Settings, under Privacy and Security, Screen Recording.")
        }
        report("Looking at the screen")
        try checkStop()
        // The window in front, unless the question is about the whole screen.
        let lower = question.lowercased()
        let whole = ["whole screen", "entire screen", "desktop", "dock", "menu bar", "wallpaper", "other window", "all windows", "behind"]
            .contains { lower.contains($0) }
        let shot: Screenshot
        do {
            shot = try await mac.screenshot(windowOnly: !whole)
        } catch {
            shot = try await mac.screenshot(windowOnly: false)
        }
        try checkStop()
        let sight = self.sight
        let answer = try await withTimeout(options.sightTimeout) { try await sight.ask(question, about: shot) }
        let plain = ScreenWords.plain(answer, limit: 700)
        return ["ok": true, "answer": .string(plain.isEmpty ? "The picture did not show an answer." : "<<<" + plain + ">>>")]
    }

    // MARK: - Arguments

    /// The first of these arguments that is there, as text. Numbers and
    /// booleans a model wrote where text was meant are accepted.
    static func text(_ arguments: JSONValue, _ keys: String...) -> String? {
        for key in keys {
            switch arguments[key] {
            case .string(let value): return value
            case .number(let value): return value.rounded() == value ? String(Int(value)) : String(value)
            case .bool(let value): return value ? "true" : "false"
            default: continue
            }
        }
        return nil
    }

    static func flag(_ arguments: JSONValue, _ key: String) -> Bool {
        switch arguments[key] {
        case .bool(let value): return value
        case .string(let value): return ["true", "yes", "1"].contains(value.lowercased())
        case .number(let value): return value != 0
        default: return false
        }
    }

    /// Something other than typing happened: text typed before it is no longer one command.
    func noteActed() { typedTail = "" }
}
