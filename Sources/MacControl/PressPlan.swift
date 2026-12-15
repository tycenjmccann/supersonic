// What "press it" means for each kind of thing, as an ordered list of ways to
// try. Accessibility first, because it works without moving the pointer and
// on things that are covered; a real click last, because it always exists.
import ApplicationServices
import Foundation

enum PressStep: Equatable {
    /// An Accessibility action by name: "AXPress", "AXPick", "AXShowMenu", "AXConfirm", "AXOpen".
    case action(String)
    /// Mark it as the selected one (rows of a list or table).
    case select
    /// Put the keyboard focus in it (text fields).
    case focus
    /// A real mouse click at its centre.
    case click
}

enum PressPlan {
    /// - Parameters:
    ///   - actions: the Accessibility actions the element offers.
    ///   - canSelect: whether its "selected" state can be set.
    static func steps(role: String, subrole: String, actions: [String], canSelect: Bool) -> [PressStep] {
        let kind = RoleNames.describe(role: role, subrole: subrole).kind
        var wanted: [String]
        switch role {
        case _ where kind == .type:
            // Pressing a text field means putting the cursor in it, never confirming it.
            return [.focus, .click]
        case "AXMenuItem":
            wanted = [kAXPressAction, kAXPickAction]
        case "AXPopUpButton", "AXMenuButton", "AXMenuBarItem":
            wanted = [kAXPressAction, kAXShowMenuAction]
        case "AXRow", "AXCell":
            wanted = [kAXPressAction]
        default:
            // Not "show menu" here: on a link or a picture that opens the right-click menu.
            wanted = [kAXPressAction, kAXConfirmAction, "AXOpen"]
        }
        var steps = wanted.filter(actions.contains).map(PressStep.action)
        if kind == .row, canSelect { steps.append(.select) }
        steps.append(.click)
        return steps
    }
}
