// Pressing and focusing the things a snapshot listed.
import AppKit
import ApplicationServices
import SuperSonicTypes

extension MacController {
    public func press(_ element: ScreenElement) async throws {
        try await run { cancel in try self.pressNow(element, cancel: cancel) }
    }

    public func focus(_ element: ScreenElement) async throws {
        try await run { cancel in
            AXElement.setTimeout(Self.actTimeout)
            let target = try self.resolve(element)
            if let node = target.node, self.focusThroughAccessibility(node) { return }
            try self.clickUncovered(target, cancel: cancel)
        }
    }

    /// What an element turned out to be when it was looked up again.
    struct Target {
        /// Its Accessibility node, or nil when all that is known is where it is.
        var node: AXElement?
        /// Where a real click should land.
        var point: CGPoint
        var pid: pid_t?
        /// For error messages: 'Send', or "The button".
        var name: String
    }

    private func pressNow(_ element: ScreenElement, cancel: CancelFlag) throws {
        AXElement.setTimeout(Self.actTimeout)
        let target = try resolve(element)
        guard let node = target.node else {
            try clickUncovered(target, cancel: cancel)
            return
        }
        let facts = node.copy([kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute])
        let role = AXElement.string(facts?[0]) ?? ""
        let subrole = AXElement.string(facts?[1]) ?? ""
        let kind = RoleNames.describe(role: role, subrole: subrole).kind
        // Only for real controls: rows and list items report "off" when they are not.
        if kind == .press || kind == .type, (facts?[2] as? NSNumber)?.boolValue == false {
            throw MacControlError.disabled(target.name)
        }
        let isRow = kind == .row
        let steps = PressPlan.steps(role: role, subrole: subrole, actions: node.actions,
                                    canSelect: isRow && node.isSettable(kAXSelectedAttribute))
        for step in steps {
            switch step {
            case .action(let name):
                let began = ProcessInfo.processInfo.systemUptime
                let result = node.perform(name)
                if result == .success { return }
                // No answer in time usually means the press landed and the app is busy with
                // what it started (a dialog it is now showing). Pressing again would do it twice.
                let waited = ProcessInfo.processInfo.systemUptime - began
                if result == .cannotComplete, waited >= Double(Self.actTimeout) * 0.9 { return }
            case .select:
                if node.set(kAXSelectedAttribute, kCFBooleanTrue) { return }
            case .focus:
                if focusThroughAccessibility(node) { return }
            case .click:
                try clickUncovered(target, cancel: cancel)
                return
            }
        }
    }

    /// Finds the element again. A snapshot is a moment old by the time it is acted on:
    /// the window may have closed, or the app may have rebuilt that part of itself.
    func resolve(_ element: ScreenElement) throws -> Target {
        let name = MacControlError.name(of: element)
        let centre = CGPoint(x: element.frame.midX, y: element.frame.midY)
        guard let known = reader.handle(for: element) else {
            // Not from a snapshot this controller remembers: look where it says it is.
            let pid = FrontApps.current(excluding: ownPID)?.pid
            let found = pid.flatMap { find(element, at: centre, in: $0) }
            return Target(node: found, point: centre, pid: pid, name: name)
        }
        let point = CGPoint(x: known.visibleFrame.midX, y: known.visibleFrame.midY)
        if known.node.string(kAXRoleAttribute) != nil {
            return Target(node: known.node, point: point, pid: known.pid, name: name)
        }
        if NSRunningApplication(processIdentifier: known.pid)?.isTerminated ?? true { throw MacControlError.appGone(known.app) }
        if let window = known.window, window.string(kAXRoleAttribute) == nil { throw MacControlError.windowClosed }
        if let again = find(element, at: point, in: known.pid) {
            return Target(node: again, point: point, pid: known.pid, name: name)
        }
        throw MacControlError.gone(name)
    }

    /// The thing of the same kind and name that the app says is at `point` now.
    private func find(_ element: ScreenElement, at point: CGPoint, in pid: pid_t) -> AXElement? {
        let tree = LiveAXTree()
        var node = AXElement.application(pid).hit(point)
        for _ in 0..<5 {
            guard let current = node, let (info, _) = tree.read(current) else { return nil }
            let role = RoleNames.describe(role: info.role, subrole: info.subrole)
            let label = Labels.label(for: info, role: role)
            // A name borrowed from the text inside it cannot be checked here; the kind and the place are.
            if role.name == element.role, label.isEmpty || element.label.isEmpty || label == element.label { return current }
            node = current.parent
        }
        return nil
    }

    private func focusThroughAccessibility(_ node: AXElement) -> Bool {
        guard node.set(kAXFocusedAttribute, kCFBooleanTrue) else { return false }
        // Some apps say yes and do nothing: believe it only when the focus is really there.
        for _ in 0..<6 {
            if node.bool(kAXFocusedAttribute) == true { return true }
            usleep(20_000)
        }
        return false
    }

    /// A real click on the element, refused when another app's window is in the way:
    /// better to say so than to click whatever is on top.
    private func clickUncovered(_ target: Target, cancel: CancelFlag) throws {
        try requireOnScreen(target.point)
        if let pid = target.pid, WindowList.isCovered(target.point, for: pid, in: WindowList.onScreen(), own: ownPID) {
            throw MacControlError.covered(target.name)
        }
        try post(InputPlans.click(at: target.point, count: 1, right: false), cancel: cancel)
    }
}
