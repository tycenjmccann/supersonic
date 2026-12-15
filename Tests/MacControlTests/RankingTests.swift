import CoreGraphics
import SuperSonicTypes
import Testing
@testable import MacControl

@Suite struct RankingTests {
    @Test func whatAPersonWouldNameComesBeforeDecoration() {
        let root = window([
            node("AXButton", subrole: "AXCloseButton"),
            node("AXStaticText", value: "Some words"),
            node("AXButton"),
            node("AXButton", title: "Greyed", enabled: false),
            node("AXButton", title: "Send"),
            node("AXTextField"),
        ])
        #expect(snapshot(of: root).summary == [
            "button Send", "text field", "button Greyed", "text Some words", "button Close window", "button",
        ])
    }

    @Test func theCapCutsDecorationFirst() {
        let chrome = (0..<20).map { _ in node("AXButton") }
        let texts = (0..<20).map { node("AXStaticText", value: "text \($0)") }
        let buttons = (0..<20).map { node("AXButton", title: "button \($0)") }
        let listed = snapshot(of: window(chrome + texts + buttons), limit: 25)
        #expect(listed.count == 25)
        #expect(listed.filter { $0.label.hasPrefix("button ") }.count == 20)
        #expect(listed.filter { $0.role == "text" }.count == 5)
        #expect(!listed.contains { $0.label.isEmpty })
    }

    @Test func readingOrderWithinATier() {
        // Read breadth first, "deep" (two levels down, on the left) is met after "shallow".
        // Listed, it comes first: it is first on the page.
        let root = window([
            node("AXGroup", [node("AXGroup", [node("AXButton", title: "deep")])]),
            node("AXButton", title: "shallow"),
        ])
        #expect(snapshot(of: root).summary == ["button deep", "button shallow"])
    }

    @Test func aSheetComesBeforeWhatIsBehindIt() {
        let root = window([
            node("AXButton", title: "Behind"),
            node("AXStaticText", value: "Also behind"),
            node("AXSheet", [node("AXStaticText", value: "Save changes?"), node("AXButton", title: "Save")]),
        ])
        #expect(snapshot(of: root).summary == ["button Save", "text Save changes?", "button Behind", "text Also behind"])
    }

    @Test func anOpenMenuComesFirst() {
        let menu = node("AXMenu", frame: rect(0, 0, 200, 300), [node("AXMenuItem", title: "New"), node("AXMenuItem", title: "Open…")])
        let root = window([node("AXButton", title: "In the window")])
        let listed = snapshot(of: root, extraRoots: [.init(node: menu, modal: true)])
        #expect(listed.summary == ["menu item New", "menu item Open…", "button In the window"])
    }

    @Test func aWebPageComesBeforeTheBrowsersOwnButtons() {
        let root = window([
            node("AXToolbar", [node("AXButton", title: "Reload"), node("AXPopUpButton", title: "Bookmarks")]),
            node("AXWebArea", [node("AXLink", title: "Learn more"), node("AXStaticText", value: "A page")]),
        ])
        #expect(snapshot(of: root).summary == ["link Learn more", "button Reload", "pop-up button Bookmarks", "text A page"])
    }

    @Test func aButtonWithNoNameBorrowsTheWordsInsideIt() {
        let root = window([node("AXButton", [node("AXImage", description: "paper plane"), node("AXStaticText", value: "Send")])])
        // The words inside are its name, and are not listed a second time as text.
        #expect(snapshot(of: root).summary == ["button Send"])
    }

    @Test func aPictureNamesAButtonOnlyWhenThereAreNoWords() {
        let root = window([node("AXButton", [node("AXImage", description: "paper plane")])])
        #expect(snapshot(of: root).summary == ["button paper plane"])
    }

    @Test func aRowIsNamedByItsText() {
        let row = node("AXRow", [
            node("AXCell", [node("AXImage", description: "folder icon"), node("AXTextField", value: "Documents")]),
            node("AXCell", [node("AXStaticText", value: "Today")]),
        ])
        let listed = snapshot(of: window([node("AXOutline", [row])]))
        #expect(listed.summary == ["row Documents, Today"])
        #expect(listed[0].canPress)
        #expect(!listed[0].canType)
    }

    @Test func aFieldInARowIsListedWhileItIsBeingEdited() {
        let row = node("AXRow", [node("AXCell", [node("AXTextField", value: "Untitled", focused: true)])])
        let listed = snapshot(of: window([node("AXOutline", [row])]))
        #expect(listed.contains { $0.role == "text field" && $0.focused })
    }

    @Test func aRowKnowsItIsSelectedWhenOnlyItsPictureSaysSo() {
        // Finder's icon view marks the picture, not the group around it.
        let item = node("AXGroup", enabled: false, [node("AXImage", title: "notes.txt", selected: true)])
        let listed = snapshot(of: window([node("AXList", [item])]))
        #expect(listed.summary == ["row notes.txt"])
        #expect(listed[0].value == "selected")
        // And it is not reported as switched off, though Finder says the group is.
        #expect(listed[0].enabled)
    }

    @Test func tableRowsOfAWebPageAreLayoutAndTheirContentsAreListed() {
        let page = node("AXWebArea", [node("AXTable", [node("AXRow", [
            node("AXCell", [node("AXStaticText", value: "Name")]),
            node("AXCell", [node("AXTextField", description: "Your name")]),
        ])])])
        #expect(snapshot(of: window([page])).summary == ["text field Your name", "text Name"])
    }

    @Test func aFieldWithNoNameUsesTheLabelTiedToIt() {
        let listed = snapshot(of: window([node("AXTextField", linked: "Email address")]))
        #expect(listed.summary == ["text field Email address"])
    }

    @Test func linkedLabelsAreNotLookedUpWhenTimeIsShort() {
        let tree = FakeTree()
        let fields = (0..<30).map { _ in node("AXTextField", linked: "Label") }
        let unhurried = snapshot(of: window(fields), tree: tree)
        #expect(tree.linkedLookups == 12)
        #expect(unhurried.filter { $0.label == "Label" }.count == 12)
        let hurried = FakeTree()
        let listed = snapshot(of: window(fields), tree: hurried, mayAskMore: { false })
        #expect(hurried.linkedLookups == 0)
        // Still listed: a field can be found as "the text field".
        #expect(listed.count == 30)
    }

    @Test func aPasswordNeverComesOut() {
        let secret = "hunter2"
        let root = window([
            node("AXSecureTextField", title: "Password", value: secret, [node("AXStaticText", value: secret)]),
            node("AXTextField", subrole: "AXSecureTextField", value: secret),
            // Even as the name of the row it sits in.
            node("AXOutline", [node("AXRow", [node("AXCell", [node("AXSecureTextField", value: secret)])])]),
            node("AXButton", [node("AXSecureTextField", value: secret)]),
        ])
        let listed = snapshot(of: root)
        #expect(!listed.contains { $0.label.contains(secret) || $0.value.contains(secret) })
        let field = listed.named("Password")
        #expect(field?.role == "password field")
        #expect(field?.canType == true)
        #expect(field?.value == "")
        #expect(listed.filter { $0.role == "password field" }.count >= 2)
    }

    @Test func thingsThatSayNothingAndDoNothingAreLeftOut() {
        let root = window([node("AXImage"), node("AXStaticText", value: "   "), node("AXGroup", title: "A group"), node("AXImage", description: "Logo")])
        #expect(snapshot(of: root).summary == ["image Logo"])
    }

    @Test func whatCanBePressedAndWhatCanBeTypedInto() {
        let listed = snapshot(of: window([
            node("AXButton", title: "B"), node("AXLink", title: "L"), node("AXCheckBox", title: "C", value: "1"),
            node("AXTextField", title: "F", value: "abc"), node("AXTextArea", title: "A"), node("AXStaticText", value: "T"),
        ]))
        #expect(listed.filter(\.canPress).map(\.label) == ["B", "L", "C"])
        #expect(listed.filter(\.canType).map(\.label) == ["F", "A"])
        #expect(listed.named("C")?.value == "on")
        #expect(listed.named("F")?.value == "abc")
        #expect(listed.named("T")?.canPress == false)
    }

    @Test func focusIsReportedOnlyWhereKeysGo() {
        let listed = snapshot(of: window([
            node("AXTextField", title: "Name", focused: true),
            node("AXList", [node("AXGroup", focused: true, [node("AXStaticText", value: "item")])]),
        ]))
        #expect(listed.named("Name")?.focused == true)
        #expect(listed.named("item")?.focused == false)
    }

    @Test func theFocusedThingIsNeverCutByTheCap() {
        let many = (0..<50).map { node("AXButton", title: "b\($0)") }
        let listed = snapshot(of: window(many + [node("AXButton", focused: true)]), limit: 10)
        #expect(listed.contains { $0.focused })
    }

    @Test func framesAreTheWholeThingAndStayInScreenPoints() {
        let listed = snapshot(of: window([node("AXButton", title: "Edge", frame: rect(950, 700, 100, 200))]))
        #expect(listed.named("Edge")?.frame == rect(950, 700, 100, 200))
    }

    @Test func whereARealClickShouldLandIsThePartOnScreen() {
        let tree = FakeTree()
        var walker = SnapshotWalker(tree: tree)
        walker.now = { 0 }
        let root = window([node("AXButton", title: "Edge", frame: rect(950, 700, 100, 200))])
        let ranked = ElementRanking.rank(walker.walk(roots: [.init(node: root, clip: fakeWindowFrame)]), tree: tree, limit: 10)
        #expect(ranked.first?.visibleFrame == rect(950, 700, 50, 100))
    }

    @Test func aCellInsideAListedRowIsNotListedAgain() {
        let row = node("AXRow", [node("AXCell", [node("AXStaticText", value: "Inbox")]), node("AXCell", [node("AXButton", title: "Delete")])])
        #expect(snapshot(of: window([node("AXTable", [row])])).summary == ["row Inbox", "button Delete"])
    }

    @Test func aHeadingKeepsTheLinkInsideIt() {
        let page = node("AXWebArea", [node("AXHeading", [node("AXLink", title: "Top story")]), node("AXHeading", [node("AXStaticText", value: "Weather")])])
        #expect(snapshot(of: window([page])).summary == ["link Top story", "heading Weather"])
    }
}
