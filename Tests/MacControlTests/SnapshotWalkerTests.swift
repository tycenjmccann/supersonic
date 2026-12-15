import CoreGraphics
import Testing
@testable import MacControl

@Suite struct SnapshotWalkerTests {
    func walk(_ root: FakeNode, tree: FakeTree = FakeTree(), limits: WalkLimits = WalkLimits()) -> SnapshotWalk<FakeNode> {
        var walker = SnapshotWalker(tree: tree)
        walker.limits = limits
        walker.now = { tree.clock }
        return walker.walk(roots: [.init(node: root, clip: root.info.frame ?? .infinite)])
    }

    @Test func breadthFirst() {
        // Two groups, each with a button. Breadth first reads both groups before either button.
        let root = window([
            node("AXGroup", title: "A", [node("AXButton", title: "a1")]),
            node("AXGroup", title: "B", [node("AXButton", title: "b1")]),
        ])
        let titles = walk(root).nodes.map(\.info.title)
        #expect(titles == ["Fake", "A", "B", "a1", "b1"])
    }

    @Test func stopsAtTheNodeCapKeepingTheShallowNodes() {
        let deep = (0..<50).map { node("AXButton", title: "deep \($0)") }
        let root = window([node("AXButton", title: "top"), node("AXGroup", deep)])
        var limits = WalkLimits()
        limits.maxNodes = 10
        let tree = FakeTree()
        let result = walk(root, tree: tree, limits: limits)
        #expect(result.end == .tooManyNodes)
        #expect(result.nodes.count == 10)
        #expect(result.nodes.contains { $0.info.title == "top" })
        #expect(tree.reads == 10)
    }

    @Test func stopsWhenTheTimeIsUp() {
        // Each read costs 10 ms on the made-up clock; the budget is 100 ms.
        let many = (0..<500).map { node("AXButton", title: "b\($0)") }
        let tree = FakeTree()
        tree.secondsPerRead = 0.01
        var limits = WalkLimits()
        limits.budget = 0.1
        let result = walk(window(many), tree: tree, limits: limits)
        #expect(result.end == .outOfTime)
        #expect(tree.reads <= 11)
        #expect(result.nodes.count >= 9)
    }

    @Test func finishesAnOrdinaryWindow() {
        let result = walk(window([node("AXButton", title: "OK")]))
        #expect(result.end == .finished)
    }

    @Test func whatIsScrolledAwayIsNotReadAtAll() {
        // A group below the window's bottom edge with a hundred buttons in it: one read, not 101.
        let hidden = node("AXGroup", frame: rect(0, 900, 1000, 3000), (0..<100).map { node("AXButton", title: "h\($0)", frame: rect(10, 1000 + CGFloat($0) * 20)) })
        let tree = FakeTree()
        let result = walk(window([node("AXButton", title: "seen"), hidden]), tree: tree)
        #expect(tree.reads == 3)
        #expect(!result.nodes.contains { $0.info.title.hasPrefix("h") })
    }

    @Test func partlyVisibleThingsKeepTheirVisiblePart() {
        let half = node("AXButton", title: "half", frame: rect(950, 10, 100, 20))
        let result = walk(window([half]))
        let found = result.nodes.first { $0.info.title == "half" }
        #expect(found?.visibleFrame == rect(950, 10, 50, 20))
    }

    @Test func aScrollAreaShowsOnlyWhatIsInsideIt() {
        // Inside the window, but above the scroll area's top edge: scrolled under the toolbar.
        let scroll = node("AXScrollArea", frame: rect(0, 100, 1000, 700), [
            node("AXLink", title: "under the toolbar", frame: rect(10, 40)),
            node("AXLink", title: "in view", frame: rect(10, 140)),
        ])
        let titles = walk(window([scroll])).nodes.map(\.info.title)
        #expect(titles.contains("in view"))
        #expect(!titles.contains("under the toolbar"))
    }

    @Test func thingsWithoutASizeAreKeptOutButLookedInto() {
        let group = node("AXGroup", frame: nil, [node("AXButton", title: "inside")])
        let result = walk(window([group]))
        #expect(result.nodes.contains { $0.info.title == "inside" })
        #expect(result.nodes.first { $0.info.role == "AXGroup" }?.visibleFrame == nil)
    }

    @Test func doesNotLookInsideTextFieldsOrPasswordFields() {
        let tree = FakeTree()
        let root = window([
            node("AXTextField", title: "Name", [node("AXStaticText", value: "inner")]),
            node("AXSecureTextField", title: "Password", [node("AXStaticText", value: "hunter2")]),
        ])
        let result = walk(root, tree: tree)
        #expect(tree.reads == 3)
        #expect(!result.nodes.contains { $0.info.value == "hunter2" || $0.info.value == "inner" })
    }

    @Test func looksInsideAButtonOnlyWhenItHasNoName() {
        let tree = FakeTree()
        let root = window([
            node("AXButton", title: "Named", [node("AXStaticText", value: "not needed")]),
            node("AXButton", [node("AXStaticText", value: "needed")]),
        ])
        let values = walk(root, tree: tree).nodes.map(\.info.value)
        #expect(values.contains("needed"))
        #expect(!values.contains("not needed"))
    }

    @Test func scrollBarsAreSkippedWhole() {
        let tree = FakeTree()
        let bar = node("AXScrollBar", [node("AXButton", subrole: "AXIncrementPage")])
        _ = walk(window([bar]), tree: tree)
        #expect(tree.reads == 2)
    }

    @Test func aNodeThatIsGoneDoesNotStopTheWalk() {
        let dead = node("AXButton", title: "dead")
        dead.gone = true
        let titles = walk(window([dead, node("AXButton", title: "alive")])).nodes.map(\.info.title)
        #expect(titles == ["Fake", "alive"])
    }

    @Test func aGroupStraightUnderAListIsARow() {
        let list = node("AXList", [node("AXGroup", [node("AXTextField", value: "notes.txt")])])
        let result = walk(window([list]))
        #expect(result.nodes.first { $0.info.role == "AXGroup" }?.role.kind == .row)
    }

    @Test func butNotInAWebPage() {
        let page = node("AXWebArea", [node("AXList", [node("AXGroup", [node("AXStaticText", value: "item")])])])
        let result = walk(window([page]))
        #expect(result.nodes.first { $0.info.role == "AXGroup" }?.role.kind == .container)
        #expect(result.nodes.first { $0.info.role == "AXStaticText" }?.inWeb == true)
    }

    @Test func whatIsUnderASheetIsMarked() {
        let root = window([node("AXButton", title: "behind"), node("AXSheet", [node("AXButton", title: "in sheet")])])
        let result = walk(root)
        #expect(result.nodes.first { $0.info.title == "in sheet" }?.modal == true)
        #expect(result.nodes.first { $0.info.title == "behind" }?.modal == false)
    }

    @Test func knowsWhetherAWebPageHasAnythingInIt() {
        #expect(!walk(window([node("AXWebArea")])).sawWebContent)
        #expect(walk(window([node("AXWebArea", [node("AXStaticText", value: "hi")])])).sawWebContent)
        #expect(!walk(window([node("AXButton", title: "native")])).sawWebContent)
    }

    @Test func depthIsLimited() {
        var chain = node("AXButton", title: "bottom")
        for _ in 0..<30 { chain = node("AXGroup", [chain]) }
        var limits = WalkLimits()
        limits.maxDepth = 10
        #expect(!walk(window([chain]), limits: limits).nodes.contains { $0.info.title == "bottom" })
        #expect(walk(window([chain])).nodes.contains { $0.info.title == "bottom" })
    }
}
