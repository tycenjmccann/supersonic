// The menu-bar menu as data. The real NSMenu and the picture of it are both
// built from this, so what is tested and what is shown cannot drift apart.
import Foundation
import SuperSonicTypes

enum MenuAction: String, Sendable {
    case toggle
    case mute
    case type
    case setup
    case settings
    case logs
    case quit
}

struct MenuEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A line of status, not clickable.
        case header
        case action(MenuAction)
        case separator
    }

    let kind: Kind
    var title: String = ""
    var hotkey: Hotkey?
    var checked = false
    var enabled = true

    static let separator = MenuEntry(kind: .separator)
}

struct MenuState: Equatable, Sendable {
    var display: HUDDisplay
    var toggle: Hotkey = .defaultToggle
    var mute: Hotkey = .defaultMute
    var onboardingFinished = true
    var missingPermissions: [OnboardingStep] = []
    /// Why a global shortcut is not working, or nil.
    var hotkeyProblem: String?
    /// Offer "Show Session Logs".
    var showsLogs = false
}

enum MenuModel {
    static func entries(_ state: MenuState) -> [MenuEntry] {
        var entries: [MenuEntry] = []
        entries.append(MenuEntry(kind: .header, title: header(state), enabled: false))
        if let problem = state.hotkeyProblem { entries.append(MenuEntry(kind: .header, title: problem, enabled: false)) }
        entries.append(.separator)

        // Setup comes first until it is done, because nothing else works well without it.
        if !state.onboardingFinished {
            entries.append(MenuEntry(kind: .action(.setup), title: "Continue Setup…"))
            entries.append(.separator)
        }
        entries.append(MenuEntry(kind: .action(.toggle), title: state.display.running ? "Stop" : "Start", hotkey: state.toggle))
        entries.append(
            MenuEntry(kind: .action(.mute), title: "Mute Microphone", hotkey: state.mute, checked: state.display.muted))
        entries.append(MenuEntry(kind: .action(.type), title: "Type a Request…"))
        entries.append(.separator)
        if state.onboardingFinished && !state.missingPermissions.isEmpty {
            let names = state.missingPermissions.map(\.name).joined(separator: ", ")
            entries.append(MenuEntry(kind: .action(.setup), title: "Turn On \(names)…"))
        }
        if state.showsLogs { entries.append(MenuEntry(kind: .action(.logs), title: "Show Session Logs")) }
        entries.append(MenuEntry(kind: .action(.settings), title: "Settings…"))
        entries.append(.separator)
        // Always there, always enabled: Quit must work whatever state the rest is in.
        entries.append(MenuEntry(kind: .action(.quit), title: "Quit SuperSonic"))
        return entries
    }

    /// The logs are offered when there is something to show or there soon will be.
    static func showsLogs(loggingOn: Bool, folderExists: Bool) -> Bool { loggingOn || folderExists }

    static func header(_ state: MenuState) -> String {
        if !state.onboardingFinished && !state.display.running { return "SuperSonic: setup not finished" }
        let words: String
        switch state.display.phase {
        case .off: words = "off"
        case .connecting: words = "connecting"
        case .listening: words = state.display.muted ? "muted" : "listening"
        case .hearing: words = "hearing you"
        case .thinking: words = "thinking"
        case .speaking: words = "speaking"
        case .acting: words = "working on your Mac"
        case .error: words = "stopped by a problem"
        }
        return "SuperSonic: \(words)"
    }
}
