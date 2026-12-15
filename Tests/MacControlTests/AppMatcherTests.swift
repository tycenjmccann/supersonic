import Testing
@testable import MacControl

@Suite struct AppMatcherTests {
    static let apps: [AppCandidate] = [
        AppCandidate(name: "Google Chrome", bundleID: "com.google.Chrome"),
        AppCandidate(name: "Chrome Remote Desktop"),
        AppCandidate(name: "Visual Studio Code", otherNames: ["Code"], bundleID: "com.microsoft.VSCode"),
        AppCandidate(name: "Xcode"),
        AppCandidate(name: "System Settings"),
        AppCandidate(name: "TextEdit"),
        AppCandidate(name: "Calculator"),
        AppCandidate(name: "Microsoft Word"),
        AppCandidate(name: "Microsoft PowerPoint"),
        AppCandidate(name: "Wordle Helper"),
        AppCandidate(name: "Photos"),
        AppCandidate(name: "Photo Booth"),
        AppCandidate(name: "zoom.us"),
        AppCandidate(name: "Safari"),
        AppCandidate(name: "Messages"),
        AppCandidate(name: "Music"),
        AppCandidate(name: "Spotify"),
        AppCandidate(name: "Finder", placeRank: 3),
        AppCandidate(name: "QuickTime Player"),
        AppCandidate(name: "Notes"),
        AppCandidate(name: "Stickies"),
        AppCandidate(name: "Final Cut Pro"),
        AppCandidate(name: "Android Studio"),
    ]

    func found(_ spoken: String) -> String? {
        if case .found(let app) = AppMatcher.find(spoken, in: Self.apps) { return app.name }
        return nil
    }

    @Test(arguments: [
        ("chrome", "Google Chrome"), ("Chrome", "Google Chrome"), ("google chrome", "Google Chrome"),
        ("vs code", "Visual Studio Code"), ("vscode", "Visual Studio Code"), ("VS Code", "Visual Studio Code"),
        ("visual studio code", "Visual Studio Code"), ("code", "Visual Studio Code"),
        ("system settings", "System Settings"), ("settings", "System Settings"), ("system preferences", "System Settings"),
        ("text edit", "TextEdit"), ("textedit", "TextEdit"), ("TextEdit", "TextEdit"),
        ("the calculator app", "Calculator"), ("calc", "Calculator"),
        ("word", "Microsoft Word"), ("power point", "Microsoft PowerPoint"), ("powerpoint", "Microsoft PowerPoint"),
        ("photo", "Photos"), ("photos", "Photos"), ("photo booth", "Photo Booth"),
        ("zoom", "zoom.us"), ("quicktime", "QuickTime Player"), ("quick time", "QuickTime Player"),
        ("xcode", "Xcode"), ("x code", "Xcode"), ("finder", "Finder"),
        ("imessage", "Messages"), ("itunes", "Music"),
        ("fcp", "Final Cut Pro"), ("fc pro", "Final Cut Pro"), ("final cut", "Final Cut Pro"), ("studio", "Android Studio"),
    ])
    func spokenNames(spoken: String, expected: String) {
        #expect(found(spoken) == expected)
    }

    @Test(arguments: [("crome", "Google Chrome"), ("safri", "Safari"), ("calculater", "Calculator"), ("spotfy", "Spotify")])
    func misheardNames(spoken: String, expected: String) {
        #expect(found(spoken) == expected)
    }

    @Test func nothingMatchesIsSaidPlainly() {
        #expect(AppMatcher.find("Sned", in: Self.apps) == .none(closest: nil))
        #expect(AppMatcher.find("", in: Self.apps) == .none(closest: nil))
        #expect(AppMatcher.find("   ", in: Self.apps) == .none(closest: nil))
    }

    @Test func theClosestNameIsOfferedWhenThereIsOne() {
        // Too far off to open on a guess, near enough to ask about.
        #expect(AppMatcher.find("stikeez", in: Self.apps) == .none(closest: "Stickies"))
    }

    @Test func aFarOffNameOpensNothing() {
        #expect(found("garageband") == nil)
        #expect(found("zzzz") == nil)
    }

    @Test func theMainApplicationsFolderWinsATie() {
        let apps = [
            AppCandidate(name: "Preview", path: "/odd/place/Preview.app", placeRank: 3),
            AppCandidate(name: "Preview", path: "/Applications/Preview.app", placeRank: 0),
        ]
        guard case .found(let app) = AppMatcher.find("preview", in: apps) else { Issue.record("not found"); return }
        #expect(app.path == "/Applications/Preview.app")
    }

    @Test func aWholeNameBeatsAWordInALongerName() {
        let apps = [AppCandidate(name: "Notes Helper Pro"), AppCandidate(name: "Notes")]
        #expect(AppMatcher.find("notes", in: apps) == .found(apps[1]))
    }

    @Test func editDistanceCountsSingleLetterChanges() {
        #expect(AppMatcher.editDistance("chrome", "crome") == 1)
        #expect(AppMatcher.editDistance("kitten", "sitting") == 3)
        #expect(AppMatcher.editDistance("", "abc") == 3)
        #expect(AppMatcher.editDistance("same", "same") == 0)
    }

    @Test func namesAreComparedWithoutFillerAccentsOrPunctuation() {
        #expect(AppMatcher.normalise("The Calculator App") == "calculator")
        #expect(AppMatcher.normalise("zoom.us") == "zoom us")
        #expect(AppMatcher.normalise("Café  Écran!") == "cafe ecran")
        // "App" alone is a name, not filler.
        #expect(AppMatcher.normalise("app") == "app")
    }
}
