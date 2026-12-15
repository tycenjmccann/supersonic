// A made-up Accessibility tree, so the snapshot logic is tested without a Mac.
import CoreGraphics
import Foundation
import SuperSonicTypes
@testable import MacControl

final class FakeNode {
    var info: AXNodeInfo
    var children: [FakeNode]
    /// What `AXTitleUIElement` would lead to.
    var linked = ""
    /// A node the app has thrown away: reading it fails.
    var gone = false

    init(_ info: AXNodeInfo, _ children: [FakeNode]) {
        self.info = info
        self.children = children
    }
}

/// Counts reads, and can make each one cost time on a made-up clock.
final class FakeTree: AXTree {
    private(set) var reads = 0
    private(set) var linkedLookups = 0
    private(set) var readRoles: [String] = []
    var clock: TimeInterval = 0
    var secondsPerRead: TimeInterval = 0

    func read(_ node: FakeNode) -> (info: AXNodeInfo, children: [FakeNode])? {
        reads += 1
        clock += secondsPerRead
        if node.gone { return nil }
        readRoles.append(node.info.role)
        return (node.info, node.children)
    }

    func linkedLabel(_ node: FakeNode) -> String {
        linkedLookups += 1
        return node.linked
    }
}

/// The window everything in these tests lives in.
let fakeWindowFrame = CGRect(x: 0, y: 0, width: 1000, height: 800)

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 100, _ h: CGFloat = 20) -> CGRect {
    CGRect(x: x, y: y, width: w, height: h)
}

/// Builds a node. Everything defaults to "a visible thing with nothing to say".
func node(
    _ role: String, subrole: String = "", title: String = "", description: String = "", value: String = "",
    placeholder: String = "", help: String = "", frame: CGRect? = rect(10, 10), enabled: Bool = true,
    focused: Bool = false, selected: Bool = false, linked: String = "", _ children: [FakeNode] = []
) -> FakeNode {
    var info = AXNodeInfo()
    info.role = role
    info.subrole = subrole
    info.title = title
    info.description = description
    info.value = value
    info.placeholder = placeholder
    info.help = help
    info.frame = frame
    info.enabled = enabled
    info.focused = focused
    info.selected = selected
    let made = FakeNode(info, children)
    made.linked = linked
    return made
}

func window(_ children: [FakeNode]) -> FakeNode {
    node("AXWindow", title: "Fake", frame: fakeWindowFrame, children)
}

/// Walks and ranks a fake window the way a real snapshot does.
func snapshot(
    of root: FakeNode, limit: Int = 300, limits: WalkLimits = WalkLimits(), tree: FakeTree = FakeTree(),
    extraRoots: [SnapshotWalker<FakeTree>.Root] = [], mayAskMore: @escaping () -> Bool = { true }
) -> [ScreenElement] {
    var walker = SnapshotWalker(tree: tree)
    walker.limits = limits
    walker.now = { tree.clock }
    let walk = walker.walk(roots: extraRoots + [.init(node: root, clip: root.info.frame ?? .infinite)])
    return ElementRanking.rank(walk, tree: tree, limit: limit, mayAskMore: mayAskMore).map(\.element)
}

extension Array where Element == ScreenElement {
    /// "button Send", "text Hello": compact enough to compare whole lists.
    var summary: [String] { map { $0.label.isEmpty ? $0.role : "\($0.role) \($0.label)" } }
    func named(_ label: String) -> ScreenElement? { first { $0.label == label } }
}
