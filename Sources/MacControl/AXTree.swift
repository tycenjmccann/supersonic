// The seam between the snapshot logic and the Mac. The walk, the ranking and
// the naming only ever see `AXTree`, so tests run them over a made-up tree.
import CoreGraphics

/// What one read of one Accessibility node gives.
struct AXNodeInfo: Equatable {
    var role = ""
    var subrole = ""
    var title = ""
    var description = ""
    var value = ""
    var placeholder = ""
    var help = ""
    /// Screen points, origin at the top left of the main display. Nil when the node has no place.
    var frame: CGRect?
    var enabled = true
    var focused = false
    var selected = false
}

/// A tree of Accessibility nodes that can be read one node at a time.
protocol AXTree {
    associatedtype Node
    /// A node's attributes and its children, or nil when the node is gone.
    /// One call per node: on the Mac every call is a round trip to the other app.
    func read(_ node: Node) -> (info: AXNodeInfo, children: [Node])?
    /// The text of the label the app has tied to this node (`AXTitleUIElement`), if any.
    /// Asked only for fields that have no name of their own.
    func linkedLabel(_ node: Node) -> String
}
