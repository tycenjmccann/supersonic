// Reads a window's Accessibility tree breadth first, within a time budget and
// a node cap, skipping what is not on screen. Breadth first so that when the
// budget runs out, what is missing is the deepest detail, not half the window.
import CoreGraphics
import Foundation

struct WalkLimits {
    /// Nodes read at most. Each is one round trip to the other app.
    var maxNodes = 2500
    /// Seconds the walk may take before it returns what it has.
    var budget: TimeInterval = 0.33
    var maxDepth = 60
}

struct WalkedNode<Node> {
    let node: Node
    let info: AXNodeInfo
    let role: RoleInfo
    /// Index of the parent in the walk, or -1 for a starting node.
    let parent: Int
    /// Under a sheet, a popover or an open menu.
    let modal: Bool
    /// Inside a web page.
    let inWeb: Bool
    /// The part of the node that shows on screen; nil when it has no size.
    let visibleFrame: CGRect?
}

enum WalkEnd: Equatable {
    case finished
    case outOfTime
    case tooManyNodes
}

struct SnapshotWalk<Node> {
    var nodes: [WalkedNode<Node>] = []
    var end = WalkEnd.finished
    /// A web page with something in it was found.
    var sawWebContent = false
}

struct SnapshotWalker<Tree: AXTree> {
    let tree: Tree
    var limits = WalkLimits()
    /// Seconds from any fixed point. Replaced in tests.
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    struct Root {
        let node: Tree.Node
        /// A sheet, popover or open menu: what is under it is listed first.
        var modal = false
        /// The part of the screen it can show in: a window's frame. Things outside are not on screen.
        var clip = CGRect.infinite
    }

    private struct Pending {
        let node: Tree.Node
        let parent: Int
        let depth: Int
        let modal: Bool
        let inWeb: Bool
        let clip: CGRect
    }

    func walk(roots: [Root]) -> SnapshotWalk<Tree.Node> {
        var out = SnapshotWalk<Tree.Node>()
        let deadline = now() + limits.budget
        var queue = roots.map { Pending(node: $0.node, parent: -1, depth: 0, modal: $0.modal, inWeb: false, clip: $0.clip) }
        var head = 0
        while head < queue.count {
            if out.nodes.count >= limits.maxNodes { out.end = .tooManyNodes; break }
            if now() >= deadline { out.end = .outOfTime; break }
            let item = queue[head]
            head += 1
            guard let (info, children) = tree.read(item.node) else { continue }
            var role = RoleNames.describe(role: info.role, subrole: info.subrole)
            if role.kind == .skip { continue }
            // A group straight under a list is one item of it (a file in Finder's column
            // view): something to pick, named by the text inside it.
            if info.role == "AXGroup", !item.inWeb, item.parent >= 0, out.nodes[item.parent].info.role == "AXList" {
                role = RoleNames.listItem
            }

            // A node with a real size that lies outside what its container shows is
            // scrolled away or hidden: neither it nor anything under it is on screen.
            var visible: CGRect?
            if let frame = info.frame, frame.width > 1, frame.height > 1 {
                let shown = frame.intersection(item.clip)
                if shown.isNull || shown.width < 2 || shown.height < 2 { continue }
                visible = shown
            }
            let isWebArea = info.role == "AXWebArea"
            if isWebArea, !children.isEmpty { out.sawWebContent = true }
            let modal = item.modal || role.modal
            let inWeb = item.inWeb || isWebArea
            out.nodes.append(WalkedNode(node: item.node, info: info, role: role, parent: item.parent, modal: modal,
                                        inWeb: inWeb, visibleFrame: visible))

            guard item.depth < limits.maxDepth, Self.descends(into: info, role: role) else { continue }
            // A scroll area shows only what is inside its own frame.
            let clip = info.role == "AXScrollArea" ? (visible ?? item.clip) : item.clip
            let index = out.nodes.count - 1
            for child in children {
                queue.append(Pending(node: child, parent: index, depth: item.depth + 1, modal: modal, inWeb: inWeb, clip: clip))
            }
        }
        return out
    }

    /// Whether anything under the node is worth a read.
    static func descends(into info: AXNodeInfo, role: RoleInfo) -> Bool {
        switch role.kind {
        case .skip, .type:
            // What is inside a text field is its own business, and a password field's doubly so.
            return false
        case .container, .row:
            return true
        case .content:
            // A heading can hold a link; text and pictures hold nothing.
            return info.role == "AXHeading"
        case .press:
            // A highlighted menu item may have its submenu open.
            if info.role == "AXMenuItem", info.selected { return true }
            // A button that names itself needs nothing from inside; one that does not
            // borrows its name from the text or picture it holds.
            return Labels.label(for: info, role: role).isEmpty
        }
    }
}
