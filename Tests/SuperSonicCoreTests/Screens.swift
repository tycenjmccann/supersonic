// Snapshots shaped like what real apps give, for the finder and dispatcher tests.
import CoreGraphics
import Foundation
import SuperSonicTypes

/// One element, with what its role usually allows filled in.
func el(
    _ n: Int, _ role: String, _ label: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, value: String = "",
    enabled: Bool = true, focused: Bool = false, press: Bool? = nil, type: Bool? = nil
) -> ScreenElement {
    let typable = ["text field", "search field", "text area", "combo box", "password field"].contains(role)
    let pressable = ["button", "link", "checkbox", "switch", "tab", "menu item", "row", "cell", "pop-up button", "radio button", "menu button"].contains(role)
    return ScreenElement(
        id: "e\(n)", role: role, label: label, value: value, frame: CGRect(x: x, y: y, width: w, height: h), enabled: enabled,
        focused: focused, canPress: press ?? pressable, canType: type ?? typable)
}

enum Screens {
    static func make(_ app: String, _ bundle: String, _ title: String, _ elements: [ScreenElement], frame: CGRect = CGRect(x: 100, y: 100, width: 900, height: 600)) -> ScreenSnapshot {
        ScreenSnapshot(app: app, bundleID: bundle, pid: 100, windowTitle: title, windowFrame: frame, elements: elements, takenAt: Date(timeIntervalSince1970: 1_000))
    }

    /// A small search app: a field, a Search button, results as plain buttons, a Close button.
    static let directory = make("Directory", "com.example.directory", "Directory", [
        el(1, "text", "", 270, 128, 80, 20, value: "Directory"),
        el(2, "text field", "Search", 280, 190, 520, 36),
        el(3, "button", "Search", 820, 190, 100, 36),
        el(4, "text", "", 280, 248, 140, 18, value: "Results for Jev"),
        el(5, "button", "Jev Okafor", 280, 286, 200, 24),
        el(6, "button", "Jev Park", 280, 320, 200, 24),
        el(7, "button", "Jevon Tate", 280, 354, 200, 24),
        el(8, "button", "Close", 900, 600, 80, 28),
    ])

    /// Finder: toolbar, a sidebar of places, and a file list that also has a Downloads folder.
    static let finder = make("Finder", "com.apple.finder", "Documents", [
        el(1, "button", "Back", 250, 112, 28, 24),
        el(2, "button", "Forward", 280, 112, 28, 24),
        el(3, "search field", "Search", 820, 112, 160, 24),
        el(4, "row", "Recents", 110, 160, 130, 22),
        el(5, "row", "Applications", 110, 184, 130, 22),
        el(6, "row", "Desktop", 110, 208, 130, 22),
        el(7, "row", "Documents", 110, 232, 130, 22),
        el(8, "row", "Downloads", 110, 256, 130, 22),
        el(9, "row", "Downloads", 260, 160, 720, 22),
        el(10, "row", "report.pdf", 260, 184, 720, 22),
        el(11, "row", "photo.jpg", 260, 208, 720, 22),
        el(12, "row", "notes.txt", 260, 232, 720, 22),
    ])

    /// Mail's compose window: Return is a new line here; Send is a button.
    static let mail = make("Mail", "com.apple.mail", "New Message", [
        el(1, "button", "Send", 120, 112, 40, 28),
        el(2, "button", "Send Later", 164, 112, 24, 28),
        el(3, "button", "Attach", 200, 112, 40, 28),
        el(4, "text field", "To", 180, 160, 700, 22, value: "sam@example.com"),
        el(5, "text field", "Subject", 180, 190, 700, 22, value: "Lunch on Friday"),
        el(6, "text area", "Message", 120, 230, 860, 440, focused: true),
        // The button's own text, as some apps list it.
        el(7, "text", "", 124, 116, 32, 20, value: "Send"),
    ])

    /// Messages: Return in the message field sends.
    static let messages = make("Messages", "com.apple.MobileSMS", "Sam Rivera", [
        el(1, "search field", "Search", 110, 112, 200, 24),
        el(2, "row", "Sam Rivera", 110, 150, 220, 60),
        el(3, "row", "Mum", 110, 212, 220, 60),
        el(4, "text", "", 360, 300, 400, 20, value: "are you on your way?"),
        el(5, "text field", "Message", 350, 650, 600, 30, focused: true),
    ])

    static let safari = make("Safari", "com.apple.Safari", "Example Domain", [
        el(1, "button", "Back", 180, 112, 28, 24),
        el(2, "button", "Forward", 210, 112, 28, 24),
        el(3, "text field", "Address and Search", 330, 112, 440, 26, value: "example.com"),
        el(4, "heading", "Example Domain", 200, 200, 400, 40),
        el(5, "text", "", 200, 260, 700, 60, value: "This domain is for use in illustrative examples in documents. You may use this domain in literature without prior coordination or asking for permission."),
        el(6, "link", "More information...", 200, 340, 150, 20),
    ])

    static let calculator = make("Calculator", "com.apple.calculator", "Calculator", [
        el(1, "text", "", 110, 130, 210, 50, value: "0"),
        el(2, "button", "All Clear", 110, 200, 50, 50), el(3, "button", "Change Sign", 164, 200, 50, 50),
        el(4, "button", "Percent", 218, 200, 50, 50), el(5, "button", "Divide", 272, 200, 50, 50),
        el(6, "button", "7", 110, 254, 50, 50), el(7, "button", "8", 164, 254, 50, 50), el(8, "button", "9", 218, 254, 50, 50),
        el(9, "button", "Multiply", 272, 254, 50, 50),
        el(10, "button", "4", 110, 308, 50, 50), el(11, "button", "5", 164, 308, 50, 50), el(12, "button", "6", 218, 308, 50, 50),
        el(13, "button", "Subtract", 272, 308, 50, 50),
        el(14, "button", "1", 110, 362, 50, 50), el(15, "button", "2", 164, 362, 50, 50), el(16, "button", "3", 218, 362, 50, 50),
        el(17, "button", "Add", 272, 362, 50, 50),
        el(18, "button", "0", 110, 416, 104, 50), el(19, "button", "Point", 218, 416, 50, 50), el(20, "button", "Equals", 272, 416, 50, 50),
    ], frame: CGRect(x: 100, y: 100, width: 232, height: 380))

    /// Two things with nearly the same name, and two with exactly the same.
    static let photos = make("Photos", "com.apple.Photos", "Library", [
        el(1, "button", "Delete Photo", 120, 112, 100, 28),
        el(2, "button", "Delete Album", 230, 112, 100, 28),
        el(3, "button", "Share", 340, 112, 60, 28),
        el(4, "image", "Beach at sunset", 200, 200, 300, 200, press: true),
        el(5, "button", "Edit", 880, 112, 60, 28),
        el(6, "button", "Edit", 880, 660, 60, 28),
    ])

    /// A web form: names that begin with ordinal words, a checkbox, a Submit button.
    static let form = make("Safari", "com.apple.Safari", "Sign up", [
        el(1, "text field", "Address and Search", 330, 112, 440, 26, value: "example.com/signup"),
        el(2, "text field", "First name", 200, 200, 300, 28),
        el(3, "text field", "Last name", 200, 240, 300, 28),
        el(4, "text field", "Email", 200, 280, 300, 28, focused: true),
        el(5, "checkbox", "Subscribe to newsletter", 200, 320, 200, 20, value: "0"),
        el(6, "button", "Submit", 200, 360, 80, 30),
        el(7, "link", "Terms", 300, 366, 50, 18),
        el(8, "link", "Privacy", 360, 366, 60, 18),
        el(9, "button", "Sign up with Apple", 200, 400, 200, 30, enabled: false),
    ])

    static let textEdit = make("TextEdit", "com.apple.TextEdit", "Untitled", [
        el(1, "text area", "", 100, 150, 900, 550, focused: true),
    ])

    static func textEdit(reading text: String) -> ScreenSnapshot {
        make("TextEdit", "com.apple.TextEdit", "Untitled", [el(1, "text area", "", 100, 150, 900, 550, value: text, focused: true)])
    }
}
