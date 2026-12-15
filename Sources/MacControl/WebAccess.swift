// Browsers and Electron apps keep their web content out of the Accessibility
// tree until something asks for it, because building it costs them. This says
// which switch to flip for which app. Pure; `SnapshotReader` does the flipping.
import Foundation

enum WebAccess {
    /// What Chromium browsers look for (it is what VoiceOver sets).
    static let enhanced = "AXEnhancedUserInterface"
    /// Electron's own switch, which does not disturb window placement the way the other can.
    static let manual = "AXManualAccessibility"

    /// The switch for an app, or nil when it needs none.
    /// `frameworks` are the names in the app bundle's Frameworks folder.
    static func attribute(bundleID: String, frameworks: [String]) -> String? {
        if frameworks.contains(where: { $0.hasPrefix("Electron Framework") }) { return manual }
        let id = bundleID.lowercased()
        if browserBundlePrefixes.contains(where: { id.hasPrefix($0) }) { return enhanced }
        // Apps built on Chromium without being a known browser.
        let chromium = ["Chromium Embedded Framework", "Chromium Framework", "Google Chrome Framework"]
        if frameworks.contains(where: { f in chromium.contains(where: { f.hasPrefix($0) }) }) { return enhanced }
        return nil
    }

    /// Safari is not here on purpose: it lists what is in its pages without being asked
    /// (measured: the same 34 elements with the switch and without).
    static let browserBundlePrefixes = [
        "com.google.chrome", "org.chromium.chromium", "com.microsoft.edgemac",
        "com.brave.browser", "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera",
        "org.mozilla.firefox", "ai.perplexity.comet", "com.openai.atlas",
    ]
}
