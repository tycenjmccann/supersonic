// Takes the snapshot on the real Mac: finds the app and window in front,
// walks the window, ranks what it found, adds the menu bar, and remembers
// which Accessibility node stands behind each listed element.
import AppKit
import ApplicationServices
import SuperSonicTypes

/// A listed element together with what is needed to act on it later.
struct ElementHandle {
    let element: ScreenElement
    let node: AXElement
    /// The part of it on screen: where a real click should land.
    let visibleFrame: CGRect
    let pid: pid_t
    let app: String
    let window: AXElement?
}

/// How the last snapshot went, for timing reports and tests.
struct SnapshotStats: Equatable {
    var seconds: TimeInterval = 0
    var nodesRead = 0
    var end = WalkEnd.finished
    /// A browser or Electron app was asked for its web content during this snapshot.
    var firstContact = false
    /// Seconds spent waiting for a browser to bring its page into the tree.
    var waitedForPage: TimeInterval = 0
}

final class SnapshotReader {
    var limits = WalkLimits()
    /// Elements returned at most, menu bar included.
    var maxElements = 300
    /// Which apps may be asked to expose their web content, by bundle id. Everything by default.
    var allowWebAccess: (String) -> Bool = { _ in true }
    private(set) var stats = SnapshotStats()

    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let tree = LiveAXTree()
    /// Apps already asked for their web content, so it is done once per app launch.
    private var contacted = Set<pid_t>()
    /// Apps that did not take the switch yet (still starting up), and how often they were asked.
    private var attempts: [pid_t: Int] = [:]
    /// When each app was asked, for those that have not shown a page since.
    private var askedAt: [pid_t: TimeInterval] = [:]
    /// Chrome waits two seconds after being asked before its pages appear (measured: 2.03 s).
    /// A snapshot taken inside that window waits for the page rather than report a browser
    /// with nothing in it. It can happen once per browser launch, and `prepare` makes it rare.
    static let pageGrace: TimeInterval = 2.4
    /// The elements of the last few snapshots by id, newest last.
    private var history: [[String: ElementHandle]] = []

    func take() -> ScreenSnapshot {
        let started = ProcessInfo.processInfo.systemUptime
        stats = SnapshotStats()
        defer { stats.seconds = ProcessInfo.processInfo.systemUptime - started }
        guard AXIsProcessTrusted(), let front = FrontApps.current(excluding: ownPID) else {
            // Without permission only the app's name is known.
            let app = NSWorkspace.shared.frontmostApplication
            return ScreenSnapshot(app: app?.localizedName ?? "", bundleID: app?.bundleIdentifier ?? "",
                                  pid: app?.processIdentifier ?? 0, windowTitle: "", windowFrame: .zero, elements: [])
        }
        let app = AXElement.application(front.pid)
        guard app.answers else {
            // The app is not answering: say which app it is and nothing more, at once.
            return ScreenSnapshot(app: front.name, bundleID: front.bundleID, pid: front.pid, windowTitle: "", windowFrame: .zero, elements: [])
        }
        stats.firstContact = exposeWebContent(of: front)

        let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute)
            ?? app.elements(kAXWindowsAttribute)?.first
        let facts = window?.copy([kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute])
        let title = AXElement.string(facts?[0]) ?? ""
        let frame = AXElement.frame(position: facts?[1], size: facts?[2]) ?? .zero

        // The menu bar first: it is small, and it tells whether a menu is open.
        let menuBar = readMenuBar(app)
        var roots: [SnapshotWalker<LiveAXTree>.Root] = []
        if let menu = menuBar.openMenu ?? popUpMenu(app, pid: front.pid) { roots.append(.init(node: menu, modal: true, clip: .infinite)) }
        if let window { roots.append(.init(node: window, clip: frame.isEmpty ? .infinite : frame)) }

        var walker = SnapshotWalker(tree: tree)
        walker.limits = limits
        // What the setup above used comes out of the walk's time, so the whole snapshot keeps to its limit.
        walker.limits.budget = max(0.05, limits.budget - (ProcessInfo.processInfo.systemUptime - started))
        var walk = walker.walk(roots: roots)
        // A browser asked for its pages a moment ago has not built them yet.
        if let asked = askedAt[front.pid] {
            let waitStart = ProcessInfo.processInfo.systemUptime
            while !walk.sawWebContent, ProcessInfo.processInfo.systemUptime - asked < Self.pageGrace {
                usleep(100_000)
                walk = walker.walk(roots: roots)
            }
            stats.waitedForPage = ProcessInfo.processInfo.systemUptime - waitStart
            if walk.sawWebContent || ProcessInfo.processInfo.systemUptime - asked >= Self.pageGrace { askedAt[front.pid] = nil }
        }
        stats.nodesRead = walk.nodes.count
        stats.end = walk.end

        let deadline = ProcessInfo.processInfo.systemUptime + 0.07
        var ranked = ElementRanking.rank(walk, tree: tree, limit: max(0, maxElements - menuBar.items.count)) {
            ProcessInfo.processInfo.systemUptime < deadline
        }
        ranked += menuBar.items

        var table: [String: ElementHandle] = [:]
        var elements: [ScreenElement] = []
        for (i, item) in ranked.enumerated() {
            let e = item.element
            let withID = ScreenElement(id: "e\(i + 1)", role: e.role, label: e.label, value: e.value, frame: e.frame,
                                       enabled: e.enabled, focused: e.focused, canPress: e.canPress, canType: e.canType)
            elements.append(withID)
            table[withID.id] = ElementHandle(element: withID, node: item.node, visibleFrame: item.visibleFrame,
                                             pid: front.pid, app: front.name, window: window)
        }
        history.append(table)
        if history.count > 4 { history.removeFirst() }
        return ScreenSnapshot(app: front.name, bundleID: front.bundleID, pid: front.pid, windowTitle: title,
                              windowFrame: frame, elements: elements)
    }

    /// The node behind an element of a recent snapshot. Ids repeat from one snapshot to
    /// the next, so the whole element must match, not only its id.
    func handle(for element: ScreenElement) -> ElementHandle? {
        for table in history.reversed() {
            if let h = table[element.id], h.element == element { return h }
        }
        // Rebuilt by the caller (rounded numbers, say): same thing in the same place will do.
        for table in history.reversed() {
            if let h = table.values.first(where: {
                $0.element.role == element.role && $0.element.label == element.label
                    && abs($0.element.frame.midX - element.frame.midX) < 2 && abs($0.element.frame.midY - element.frame.midY) < 2
            }) { return h }
        }
        return nil
    }

    // MARK: - Web content

    /// Makes the next snapshot treat every app as new (tests use it to compare before and after).
    func forgetContacts() { contacted.removeAll(); attempts.removeAll(); askedAt.removeAll() }

    /// Flips the switch that makes a browser or Electron app list what is in its pages.
    /// True when it was flipped just now. Called for the app in front at every snapshot, and
    /// ahead of time by `prepare` so the page is there before anyone asks.
    @discardableResult
    func exposeWebContent(of front: FrontApp) -> Bool {
        guard !contacted.contains(front.pid) else { return false }
        if contacted.count > 200 { contacted.removeAll(); askedAt.removeAll(); attempts.removeAll() }
        guard allowWebAccess(front.bundleID), !front.bundlePath.isEmpty else {
            contacted.insert(front.pid)
            return false
        }
        let frameworks = (try? FileManager.default.contentsOfDirectory(atPath: front.bundlePath + "/Contents/Frameworks")) ?? []
        guard let attribute = WebAccess.attribute(bundleID: front.bundleID, frameworks: frameworks) else {
            contacted.insert(front.pid)
            return false
        }
        let app = AXElement.application(front.pid)
        if app.bool(attribute) == true {
            contacted.insert(front.pid)
            return false
        }
        // Chrome answers "not implemented" and does it anyway; Electron's switch may not be
        // readable at all. So either sign will do: the app said yes, or the value reads back on.
        let accepted = app.set(attribute, kCFBooleanTrue)
        let on = app.bool(attribute) == true
        guard accepted || on else {
            // An app still starting up does not answer yet: try again at the next few snapshots.
            attempts[front.pid, default: 0] += 1
            if attempts[front.pid, default: 0] >= 4 { contacted.insert(front.pid) }
            return false
        }
        contacted.insert(front.pid)
        // Only a browser that confirms the switch is waited for: it is Chrome that takes two seconds.
        if on, attribute == WebAccess.enhanced { askedAt[front.pid] = ProcessInfo.processInfo.systemUptime }
        return true
    }

    /// Asks an app for its web content before it is needed (when it comes to the front, or
    /// is opened), so that by the first snapshot the page is already there.
    func prepare(pid: pid_t) {
        guard AXIsProcessTrusted(), pid != ownPID, let app = FrontApps.describe(pid) else { return }
        exposeWebContent(of: app)
    }

    // MARK: - Menus

    private struct MenuBar {
        var items: [RankedElement<AXElement>] = []
        /// The menu hanging open from the menu bar, if one is.
        var openMenu: AXElement?
    }

    /// The top-level menus ("File", "Edit"), so "the File menu" can be found and pressed.
    private func readMenuBar(_ app: AXElement) -> MenuBar {
        var out = MenuBar()
        guard let bar = app.element(kAXMenuBarAttribute), let (_, titles) = tree.read(bar) else { return out }
        for item in titles.prefix(24) {
            guard let (info, children) = tree.read(item), info.role == "AXMenuBarItem" else { continue }
            let role = RoleNames.describe(role: info.role, subrole: info.subrole)
            let label = Labels.label(for: info, role: role)
            guard !label.isEmpty, let frame = info.frame else { continue }
            if info.selected, out.openMenu == nil { out.openMenu = children.first }
            let element = ScreenElement(id: "", role: role.name, label: label, value: info.selected ? "open" : "", frame: frame,
                                        enabled: info.enabled, canPress: true)
            out.items.append(RankedElement(element: element, node: item, visibleFrame: frame))
        }
        return out
    }

    /// A menu that is open but does not hang from the menu bar: a right-click menu, or the
    /// list of a pop-up button. It belongs to whatever was clicked, which could be anywhere
    /// in the tree, so it is found from the outside: the window server puts every open menu
    /// in a window on the menu layer, and the app says what is in the middle of that window.
    private func popUpMenu(_ app: AXElement, pid: pid_t) -> AXElement? {
        for window in WindowList.onScreen() where window.pid == pid && window.layer == WindowList.menuLayer {
            let middle = CGPoint(x: window.frame.midX, y: window.frame.midY)
            if let hit = app.hit(middle), let menu = topMenu(from: hit) { return menu }
        }
        return nil
    }

    /// The outermost menu that `node` is in or is.
    private func topMenu(from node: AXElement) -> AXElement? {
        var node = node
        var top: AXElement?
        for _ in 0..<8 {
            let role = node.role
            guard role == "AXMenu" || role == "AXMenuItem" else { break }
            if role == "AXMenu" { top = node }
            guard let parent = node.parent else { break }
            node = parent
        }
        return top
    }
}
