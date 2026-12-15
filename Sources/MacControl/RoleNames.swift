// Accessibility role names ("AXPopUpButton") turned into the words a person
// would say, plus what each kind of thing is good for.

/// How the snapshot treats a node.
enum ElementKind: Equatable {
    /// Can be pressed: a button, a link, a checkbox, a tab, a menu item.
    case press
    /// Text can be typed into it.
    case type
    /// Worth reading but not operating: text, a heading, an image.
    case content
    /// A line of a table or list. Pressing it selects it.
    case row
    /// Holds other things. Never listed itself.
    case container
    /// Not listed, and nothing under it is either (scroll bars, rulers).
    case skip
}

struct RoleInfo: Equatable {
    /// Plain words: "button", "text field", "link".
    let name: String
    let kind: ElementKind
    /// A password field: its content is never read out.
    var secure = false
    /// The close, minimise and zoom buttons every window has.
    var windowChrome = false
    /// Opens a sheet-like layer that takes over: a sheet, a popover, an open menu.
    var modal = false
}

enum RoleNames {
    static func describe(role: String, subrole: String) -> RoleInfo {
        if isSecure(role: role, subrole: subrole) {
            return RoleInfo(name: "password field", kind: .type, secure: true)
        }
        switch role {
        case "AXButton":
            let chrome = windowChromeLabels[subrole] != nil
            return RoleInfo(name: "button", kind: .press, windowChrome: chrome)
        case "AXLink": return RoleInfo(name: "link", kind: .press)
        case "AXTextField":
            return RoleInfo(name: subrole == "AXSearchField" ? "search field" : "text field", kind: .type)
        case "AXSearchField": return RoleInfo(name: "search field", kind: .type)
        case "AXTextArea": return RoleInfo(name: "text area", kind: .type)
        case "AXComboBox": return RoleInfo(name: "combo box", kind: .type)
        case "AXDateField": return RoleInfo(name: "date field", kind: .type)
        case "AXTimeField": return RoleInfo(name: "time field", kind: .type)
        case "AXCheckBox":
            let name = subrole == "AXSwitch" ? "switch" : subrole == "AXToggle" ? "toggle" : "checkbox"
            return RoleInfo(name: name, kind: .press)
        case "AXRadioButton":
            return RoleInfo(name: subrole == "AXTabButton" ? "tab" : "radio button", kind: .press)
        case "AXTab": return RoleInfo(name: "tab", kind: .press)
        case "AXPopUpButton": return RoleInfo(name: "pop-up button", kind: .press)
        case "AXMenuButton": return RoleInfo(name: "menu button", kind: .press)
        case "AXMenuItem": return RoleInfo(name: "menu item", kind: .press)
        case "AXMenuBarItem": return RoleInfo(name: "menu", kind: .press)
        case "AXDisclosureTriangle": return RoleInfo(name: "disclosure triangle", kind: .press)
        case "AXColorWell": return RoleInfo(name: "color well", kind: .press)
        case "AXDockItem": return RoleInfo(name: "dock item", kind: .press)
        case "AXRow": return RoleInfo(name: "row", kind: .row)
        case "AXCell": return RoleInfo(name: "cell", kind: .row)
        case "AXStaticText": return RoleInfo(name: "text", kind: .content)
        case "AXHeading": return RoleInfo(name: "heading", kind: .content)
        case "AXImage": return RoleInfo(name: "image", kind: .content)
        case "AXSlider": return RoleInfo(name: "slider", kind: .content)
        case "AXIncrementor": return RoleInfo(name: "stepper", kind: .container)
        case "AXProgressIndicator": return RoleInfo(name: "progress bar", kind: .content)
        case "AXLevelIndicator": return RoleInfo(name: "level indicator", kind: .content)
        case "AXSheet": return RoleInfo(name: "sheet", kind: .container, modal: true)
        case "AXPopover": return RoleInfo(name: "popover", kind: .container, modal: true)
        case "AXMenu": return RoleInfo(name: "menu", kind: .container, modal: true)
        case "AXScrollBar", "AXValueIndicator", "AXGrowArea", "AXRuler", "AXRulerMarker", "AXMatte", "AXHandle",
             "AXSplitter", "AXMenuBar", "AXColumn", "AXBusyIndicator":
            return RoleInfo(name: plain(role), kind: .skip)
        default:
            return RoleInfo(name: plain(role), kind: .container)
        }
    }

    /// One entry of a list that the app builds from plain groups.
    static let listItem = RoleInfo(name: "row", kind: .row)

    /// Password fields report either role or subrole `AXSecureTextField`.
    static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    /// Names for buttons that have none of their own but a telling subrole.
    static let windowChromeLabels: [String: String] = [
        "AXCloseButton": "Close window",
        "AXMinimizeButton": "Minimize window",
        "AXZoomButton": "Zoom window",
        "AXFullScreenButton": "Full screen",
    ]

    static let subroleLabels: [String: String] = windowChromeLabels.merging([
        "AXIncrementArrow": "Increase",
        "AXDecrementArrow": "Decrease",
        "AXIncrementPage": "Page up",
        "AXDecrementPage": "Page down",
    ]) { first, _ in first }

    /// "AXLevelIndicator" becomes "level indicator".
    static func plain(_ role: String) -> String {
        var words = ""
        for ch in role.dropFirst(role.hasPrefix("AX") ? 2 : 0) {
            if ch.isUppercase, !words.isEmpty, words.last?.isUppercase == false { words.append(" ") }
            words.append(ch)
        }
        return words.lowercased()
    }
}
