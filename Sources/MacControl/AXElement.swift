// A thin wrapper over the Mac's Accessibility calls. Every read fails soft
// (nil, empty or false) so callers fall back instead of handling an error at
// each step. Each call is a round trip to the other app: keep them few.
//
// The wrapper is adapted from Freefall (MIT License, Copyright (c) 2026
// Freefall contributors): app/Sources/FreefallClient/AX.swift. See
// THIRD-PARTY-NOTICES.md.
import ApplicationServices
import Foundation

struct AXElement {
    let ref: AXUIElement

    init(_ ref: AXUIElement) { self.ref = ref }

    static func application(_ pid: pid_t) -> AXElement { AXElement(AXUIElementCreateApplication(pid)) }
    static var systemWide: AXElement { AXElement(AXUIElementCreateSystemWide()) }

    /// How long any Accessibility call in this process may wait for the other app.
    /// The system default is 6 seconds, which would let one hung app freeze the agent.
    static func setTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(systemWide.ref, seconds)
    }

    // MARK: Reading

    func copy(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success ? value : nil
    }

    /// False when the app does not answer at all within the time allowed (it is hung, or
    /// busy starting up). Asked once before a snapshot, so a dead app costs one wait, not ten.
    var answers: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, kAXRoleAttribute as CFString, &value) != .cannotComplete
    }

    /// Several attributes in one round trip. Missing ones come back nil.
    /// Nil for the whole call when the element is gone or the app does not answer.
    func copy(_ names: [String]) -> [CFTypeRef?]? {
        var values: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(ref, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        guard err == .success, let list = values as? [AnyObject], list.count == names.count else { return nil }
        return list.map { item -> CFTypeRef? in
            // A missing attribute is reported as an error value in its slot.
            if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError { return nil }
            if item is NSNull { return nil }
            return item
        }
    }

    /// The part of a text area's text that is on screen now, and where the cursor sits in it
    /// (0 at its start, 1 at its end; nil when it is out of view). Nil when the app does not say.
    /// Never more than `limit` characters: of a longer part, the half the cursor is in.
    func visibleText(atMost limit: Int) -> (text: String, cursor: Double?)? {
        guard var range = Self.range(copy(kAXVisibleCharacterRangeAttribute)), range.length > 0 else { return nil }
        let cursor = Self.range(copy(kAXSelectedTextRangeAttribute)).flatMap { selected -> Double? in
            let offset = selected.location - range.location
            return offset >= 0 && offset <= range.length ? Double(offset) / Double(range.length) : nil
        }
        if range.length > limit {
            if (cursor ?? 0) > 0.5 { range.location += range.length - limit }
            range.length = limit
        }
        guard let wanted = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(ref, kAXStringForRangeParameterizedAttribute as CFString, wanted, &out)
        guard err == .success, let text = out as? String, !text.isEmpty else { return nil }
        return (text, cursor)
    }

    static func range(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    func string(_ name: String) -> String? { Self.string(copy(name)) }
    func bool(_ name: String) -> Bool? { (copy(name) as? NSNumber)?.boolValue }
    func element(_ name: String) -> AXElement? { Self.element(copy(name)) }
    func elements(_ name: String) -> [AXElement]? { Self.elements(copy(name)) }

    var role: String { string(kAXRoleAttribute) ?? "" }
    var subrole: String { string(kAXSubroleAttribute) ?? "" }
    var parent: AXElement? { element(kAXParentAttribute) }
    var frame: CGRect? { Self.frame(position: copy(kAXPositionAttribute), size: copy(kAXSizeAttribute)) }

    var pid: pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(ref, &p)
        return p
    }

    var actions: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ref, &names) == .success, let list = names as? [String] else { return [] }
        return list
    }

    func isSettable(_ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(ref, name as CFString, &settable) == .success && settable.boolValue
    }

    /// The element the app itself says is at a screen point.
    func hit(_ point: CGPoint) -> AXElement? {
        var out: AXUIElement?
        guard AXUIElementCopyElementAtPosition(ref, Float(point.x), Float(point.y), &out) == .success, let found = out else {
            return nil
        }
        return AXElement(found)
    }

    // MARK: Acting

    func perform(_ action: String) -> AXError { AXUIElementPerformAction(ref, action as CFString) }

    @discardableResult
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(ref, name as CFString, value) == .success
    }

    func isSame(as other: AXElement) -> Bool { CFEqual(ref, other.ref) }

    // MARK: Converting what comes back

    static func string(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return number(n) }
        return nil
    }

    /// 1 stays "1", 0.5 stays "0.5", and 0.30000001 does not become a mouthful.
    static func number(_ n: NSNumber) -> String {
        let d = n.doubleValue
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(format: "%.3g", d)
    }

    static func element(_ value: CFTypeRef?) -> AXElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }

    static func elements(_ value: CFTypeRef?) -> [AXElement]? {
        guard let list = value as? [AnyObject] else { return nil }
        return list.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? AXElement($0 as! AXUIElement) : nil }
    }

    static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else {
            return nil
        }
        return CGRect(origin: origin, size: extent)
    }
}
