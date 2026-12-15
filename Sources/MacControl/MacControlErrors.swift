// Every failure this module reports, in one place and in plain words: the
// voice model reads these out, so they say what went wrong, not which call.
import Foundation
import SuperSonicTypes

extension MacControlError {
    static let accessibilityOff = MacControlError("Accessibility permission is off")
    static let screenRecordingOff = MacControlError("Screen Recording permission is off")
    static let windowClosed = MacControlError("The window closed")
    static let offScreen = MacControlError("That point is off the screen")
    static let noWindow = MacControlError("There is no window in front to take a picture of")

    static func appGone(_ app: String) -> MacControlError {
        MacControlError("\(app.isEmpty ? "The app" : app) is no longer open")
    }

    static func gone(_ name: String) -> MacControlError { MacControlError("\(name) is no longer there") }
    static func disabled(_ name: String) -> MacControlError { MacControlError("\(name) is disabled") }
    static func covered(_ name: String) -> MacControlError { MacControlError("\(name) is covered by another window") }

    static func noApp(_ spoken: String, closest: String?) -> MacControlError {
        if let closest { return MacControlError("No app matches '\(spoken)'. The closest is '\(closest)'") }
        return MacControlError("No app matches '\(spoken)'")
    }

    static func cannotOpen(_ what: String) -> MacControlError { MacControlError("Could not open \(what)") }

    /// How an element is named in a sentence: 'Send', or "The button" when it has no name.
    static func name(of element: ScreenElement) -> String {
        element.label.isEmpty ? "The \(element.role.isEmpty ? "thing" : element.role)" : "'\(element.label)'"
    }
}
