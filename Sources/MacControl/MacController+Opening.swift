// Opening apps by the name a person says, and web addresses.
import AppKit
import SuperSonicTypes

extension MacController {
    public func open(app name: String) async throws -> String {
        var match = AppMatcher.find(name, in: candidates(fresh: false))
        // Installed a moment ago, perhaps: look at the disk again before giving up.
        if case .none = match { match = AppMatcher.find(name, in: candidates(fresh: true)) }
        guard case .found(let app) = match else {
            if case .none(let closest) = match { throw MacControlError.noApp(name, closest: closest) }
            throw MacControlError.noApp(name, closest: nil)
        }
        if let front = FrontApps.current(excluding: ownPID), !app.bundleID.isEmpty, front.bundleID == app.bundleID {
            return app.name
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let running: NSRunningApplication
        do {
            // Launches it, or brings it forward when it is already running (and gives
            // it a window if it has none, the way a click on its Dock icon does).
            running = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: config)
        } catch {
            throw MacControlError.cannotOpen(app.name)
        }
        prepare(running.processIdentifier)
        await waitUntilFront(running.processIdentifier)
        return app.name
    }

    public func open(url: URL) async throws {
        // "example.com" is what people say; the Mac needs "https://example.com".
        var address = url
        if url.scheme == nil, let fixed = URL(string: "https://" + url.absoluteString) { address = fixed }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            let handler = try await NSWorkspace.shared.open(address, configuration: config)
            prepare(handler.processIdentifier)
            await waitUntilFront(handler.processIdentifier)
        } catch {
            throw MacControlError.cannotOpen(address.absoluteString)
        }
    }

    /// A browser just opened is asked for its pages at once: they take it two seconds.
    private func prepare(_ pid: pid_t) {
        queue.async { self.reader.prepare(pid: pid) }
    }

    /// Installed apps plus running ones (an app run from a build folder is not "installed").
    private func candidates(fresh: Bool) -> [AppCandidate] {
        var list = apps.all(fresh: fresh)
        let known = Set(list.map(\.path))
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let url = app.bundleURL, !known.contains(url.path) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let other = [app.localizedName].compactMap { $0 }.filter { $0 != name }
            list.append(AppCandidate(name: name, otherNames: other, bundleID: app.bundleIdentifier ?? "", path: url.path, placeRank: 1))
        }
        return list
    }

    /// Returns when the app is the one in front, or after two seconds: an app that is
    /// slow to start should not hold up the conversation.
    private func waitUntilFront(_ pid: pid_t) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if FrontApps.current(excluding: ownPID)?.pid == pid { return }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}
