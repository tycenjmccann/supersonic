// The real Accessibility tree, read one node per round trip.
import ApplicationServices
import Foundation

struct LiveAXTree: AXTree {
    /// Everything the snapshot needs from a node, asked for in one call.
    private static let names: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute,
        kAXFocusedAttribute, kAXSelectedAttribute, kAXChildrenAttribute,
    ]
    /// A document can be megabytes; nobody reads more than this of it aloud.
    private static let longestText = 2000

    func read(_ node: AXElement) -> (info: AXNodeInfo, children: [AXElement])? {
        guard let v = node.copy(Self.names) else { return readOneByOne(node) }
        var info = AXNodeInfo()
        info.role = AXElement.string(v[0]) ?? ""
        info.subrole = AXElement.string(v[1]) ?? ""
        info.title = Self.text(v[2])
        info.description = Self.text(v[3])
        // A password field's content stops here: it is not kept, not even in memory.
        info.value = RoleNames.isSecure(role: info.role, subrole: info.subrole) ? "" : Self.text(v[4])
        info.placeholder = Self.text(v[5])
        info.help = Self.text(v[6])
        info.frame = AXElement.frame(position: v[7], size: v[8])
        info.enabled = (v[9] as? NSNumber)?.boolValue ?? true
        info.focused = (v[10] as? NSNumber)?.boolValue ?? false
        info.selected = (v[11] as? NSNumber)?.boolValue ?? false
        Self.addVisibleText(to: &info, from: node)
        return (info, children(of: node, role: info.role, all: AXElement.elements(v[12]) ?? []))
    }

    /// For the few apps that do not answer the combined call.
    private func readOneByOne(_ node: AXElement) -> (info: AXNodeInfo, children: [AXElement])? {
        guard let role = node.string(kAXRoleAttribute) else { return nil }
        var info = AXNodeInfo()
        info.role = role
        info.subrole = node.subrole
        info.title = Self.text(node.copy(kAXTitleAttribute))
        info.description = Self.text(node.copy(kAXDescriptionAttribute))
        if !RoleNames.isSecure(role: role, subrole: info.subrole) { info.value = Self.text(node.copy(kAXValueAttribute)) }
        info.placeholder = Self.text(node.copy(kAXPlaceholderValueAttribute))
        info.frame = node.frame
        info.enabled = node.bool(kAXEnabledAttribute) ?? true
        info.focused = node.bool(kAXFocusedAttribute) ?? false
        Self.addVisibleText(to: &info, from: node)
        return (info, children(of: node, role: role, all: node.elements(kAXChildrenAttribute) ?? []))
    }

    /// A terminal's text area holds hours of old lines and a document holds every page. What
    /// matters is what is on screen now, so a long text area is asked for that part as well.
    /// One more round trip, and only for a text area with more text than is reported anyway.
    private static func addVisibleText(to info: inout AXNodeInfo, from node: AXElement) {
        guard info.role == "AXTextArea", info.value.count > Labels.valueLimit,
            let shown = node.visibleText(atMost: longestText * 2)
        else { return }
        info.visibleText = shown.text
        info.cursorInVisible = shown.cursor
    }

    /// A table can hold ten thousand rows of which thirty show. Ask for those.
    private func children(of node: AXElement, role: String, all: [AXElement]) -> [AXElement] {
        switch role {
        case "AXTable", "AXOutline":
            guard let rows = node.elements(kAXVisibleRowsAttribute) else { return all }
            return [node.element(kAXHeaderAttribute)].compactMap { $0 } + rows
        case "AXList":
            return all.count > 60 ? (node.elements(kAXVisibleChildrenAttribute) ?? all) : all
        default:
            return all
        }
    }

    func linkedLabel(_ node: AXElement) -> String {
        guard let label = node.element(kAXTitleUIElementAttribute) else { return "" }
        return label.string(kAXValueAttribute) ?? label.string(kAXTitleAttribute) ?? ""
    }

    private static func text(_ value: CFTypeRef?) -> String {
        guard let s = AXElement.string(value) else { return "" }
        return s.count > longestText ? String(s.prefix(longestText)) : s
    }
}
