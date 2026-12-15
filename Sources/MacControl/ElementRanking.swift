// Turns the nodes a walk found into the short list the agent gets: what a
// person would name comes first, decoration last, and the list is capped.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// One listed thing together with the node it came from, so it can be pressed later.
struct RankedElement<Node> {
    var element: ScreenElement
    let node: Node
    /// The part of it that shows on screen: where a real click should land.
    let visibleFrame: CGRect
}

enum ElementRanking {
    /// Lower comes first.
    enum Tier: Int, Comparable {
        /// Can be pressed or typed into, has a name, is switched on. Also whatever has the focus.
        case primary = 0
        /// The same, but greyed out.
        case disabled = 1
        /// Text, headings, pictures: worth reading, not operating.
        case content = 2
        /// Buttons nobody could name, and the close, minimise and zoom buttons.
        case decoration = 3

        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    static func tier(role: RoleInfo, label: String, enabled: Bool, focused: Bool) -> Tier {
        if focused { return .primary }
        if role.windowChrome { return .decoration }
        switch role.kind {
        case .type:
            // A field can always be called "the text field", name or no name.
            return enabled ? .primary : .disabled
        case .press, .row:
            if label.isEmpty { return .decoration }
            return enabled ? .primary : .disabled
        case .content, .container, .skip:
            return .content
        }
    }

    /// Whether to report the keyboard focus as being here. Only for things that take keys:
    /// some lists call every one of their rows focused.
    static func focused(_ info: AXNodeInfo, _ role: RoleInfo) -> Bool {
        info.focused && (role.kind == .type || role.kind == .press)
    }

    /// Rows can always be picked. Finder marks the groups that stand for its icons as
    /// switched off, and they are not.
    static func enabled(_ info: AXNodeInfo, _ role: RoleInfo) -> Bool {
        role.kind == .row ? true : info.enabled
    }

    private struct Candidate {
        let index: Int
        let label: String
        let value: String
        let tier: Tier
    }

    /// The elements of a walk, best first, at most `limit` of them. Ids are not set here.
    /// `mayAskMore` is asked before each extra read for a linked label, so a slow app cannot
    /// push the snapshot past its time.
    static func rank<Tree: AXTree>(
        _ walk: SnapshotWalk<Tree.Node>, tree: Tree, limit: Int, mayAskMore: () -> Bool = { true }
    ) -> [RankedElement<Tree.Node>] {
        let nodes = walk.nodes
        if nodes.isEmpty { return [] }

        var kids = [[Int]](repeating: [], count: nodes.count)
        var roots: [Int] = []
        for (i, n) in nodes.enumerated() {
            if n.parent < 0 { roots.append(i) } else { kids[n.parent].append(i) }
        }
        let order = readingOrder(roots: roots, kids: kids, count: nodes.count)

        // 1. Which nodes could be listed at all.
        var listed = [Bool](repeating: false, count: nodes.count)
        for (i, n) in nodes.enumerated() where n.visibleFrame != nil {
            switch n.role.kind {
            case .press, .type, .content: listed[i] = true
            case .row:
                // Rows and cells of a web page are layout, not things to pick.
                // A cell inside a listed row is part of that row.
                listed[i] = !n.inWeb && !(n.info.role == "AXCell" && hasAncestor(i, nodes) { listed[$0] && nodes[$0].info.role == "AXRow" })
            case .container, .skip: break
            }
        }

        // 2. Text inside a button, link, row or heading is that thing's name, not a thing of its own.
        var isNameOf = [Int?](repeating: nil, count: nodes.count)
        for (i, n) in nodes.enumerated() where listed[i] {
            let lendsName = n.role.kind == .content && n.info.role != "AXHeading"
            // A row's text field is its name too (a file's name in a list), unless it is being edited.
            let fieldInRow = n.role.kind == .type && !n.info.focused && !n.inWeb
            guard lendsName || fieldInRow else { continue }
            let owner = nearestAncestor(i, nodes) { j in
                guard listed[j] else { return false }
                let k = nodes[j].role.kind
                if fieldInRow { return k == .row }
                return k == .press || k == .row || nodes[j].info.role == "AXHeading"
            }
            if let owner {
                isNameOf[i] = owner
                listed[i] = false
            }
        }

        // 3. Names: its own, else the label tied to it, else the words inside it.
        var linkedAsked = 0
        var candidates: [Candidate] = []
        for (i, n) in nodes.enumerated() where listed[i] {
            var label = Labels.label(for: n.info, role: n.role)
            if label.isEmpty, n.role.kind == .type || n.info.role == "AXPopUpButton" || n.info.role == "AXSlider",
               linkedAsked < 12, mayAskMore() {
                linkedAsked += 1
                label = Labels.clean(tree.linkedLabel(n.node), limit: Labels.labelLimit)
            }
            if label.isEmpty, n.role.kind == .press || n.role.kind == .row || n.info.role == "AXHeading" {
                label = borrowedLabel(i, nodes: nodes, kids: kids, separator: n.role.kind == .row ? ", " : " ")
            }
            var info = n.info
            // Some lists mark the picture or the name inside a row as selected, not the row.
            if n.role.kind == .row, !info.selected { info.selected = holdsSelection(i, nodes: nodes, kids: kids) }
            let value = Labels.value(for: info, role: n.role, label: label)
            // Something that cannot be used and says nothing is not worth a line.
            if n.role.kind == .content, label.isEmpty, value.isEmpty { continue }
            let tier = tier(role: n.role, label: label, enabled: enabled(n.info, n.role), focused: focused(n.info, n.role))
            candidates.append(Candidate(index: i, label: label, value: value, tier: tier))
        }

        // 4. Whatever is in a sheet, popover or open menu comes first: it has the user's attention.
        //    Then by tier. Within a tier a web page comes before the browser's own buttons
        //    (in a browser the page is what the user means, and Chrome lists its toolbar and
        //    every bookmark first). Then reading order, so "the second result" means what it says.
        candidates.sort { a, b in
            let (na, nb) = (nodes[a.index], nodes[b.index])
            if na.modal != nb.modal { return na.modal }
            if a.tier != b.tier { return a.tier < b.tier }
            // Where the keys go is the first thing to know, and must never fall to the cap.
            let (fa, fb) = (focused(na.info, na.role), focused(nb.info, nb.role))
            if fa != fb { return fa }
            if na.inWeb != nb.inWeb { return na.inWeb }
            return order[a.index] < order[b.index]
        }

        return candidates.prefix(max(0, limit)).map { c in
            let n = nodes[c.index]
            let kind = n.role.kind
            let element = ScreenElement(
                id: "", role: n.role.name, label: c.label, value: c.value,
                frame: n.info.frame ?? .zero, enabled: enabled(n.info, n.role), focused: focused(n.info, n.role),
                canPress: kind == .press || kind == .row, canType: kind == .type
            )
            return RankedElement(element: element, node: n.node, visibleFrame: n.visibleFrame ?? n.info.frame ?? .zero)
        }
    }

    /// Position of each node when the tree is read top to bottom (parents before children).
    static func readingOrder(roots: [Int], kids: [[Int]], count: Int) -> [Int] {
        var order = [Int](repeating: 0, count: count)
        var next = 0
        var stack = Array(roots.reversed())
        while let i = stack.popLast() {
            order[i] = next
            next += 1
            stack.append(contentsOf: kids[i].reversed())
        }
        return order
    }

    private static func nearestAncestor<Node>(_ i: Int, _ nodes: [WalkedNode<Node>], where match: (Int) -> Bool) -> Int? {
        var p = nodes[i].parent
        while p >= 0 {
            if match(p) { return p }
            p = nodes[p].parent
        }
        return nil
    }

    private static func hasAncestor<Node>(_ i: Int, _ nodes: [WalkedNode<Node>], where match: (Int) -> Bool) -> Bool {
        nearestAncestor(i, nodes, where: match) != nil
    }

    /// Whether anything inside a row says it is selected.
    static func holdsSelection<Node>(_ i: Int, nodes: [WalkedNode<Node>], kids: [[Int]]) -> Bool {
        var stack = kids[i]
        var looked = 0
        while let j = stack.popLast(), looked < 12 {
            looked += 1
            if nodes[j].info.selected { return true }
            stack.append(contentsOf: kids[j])
        }
        return false
    }

    /// The first few pieces of text inside a node, in reading order. Never a password.
    /// Pictures' descriptions count only when there is no text: a folder's row is
    /// "Documents", not "Documents, folder icon".
    static func borrowedLabel<Node>(_ i: Int, nodes: [WalkedNode<Node>], kids: [[Int]], separator: String) -> String {
        var words: [String] = []
        var pictures: [String] = []
        var stack = Array(kids[i].reversed())
        while let j = stack.popLast(), words.count < 3 {
            let n = nodes[j]
            if !n.role.secure {
                if n.info.role == "AXImage" {
                    let text = Labels.label(for: n.info, role: n.role)
                    if !text.isEmpty, !pictures.contains(text), pictures.count < 2 { pictures.append(text) }
                } else if n.role.kind == .content || n.role.kind == .type {
                    let text = n.role.kind == .type ? Labels.clean(n.info.value, limit: Labels.labelLimit) : Labels.label(for: n.info, role: n.role)
                    if !text.isEmpty, !words.contains(text) { words.append(text) }
                }
            }
            stack.append(contentsOf: kids[j].reversed())
        }
        return Labels.clean((words.isEmpty ? pictures : words).joined(separator: separator), limit: Labels.labelLimit)
    }
}
