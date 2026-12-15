import CoreGraphics
import Testing
@testable import MacControl

@Suite struct RoleNameTests {
    @Test(arguments: [
        ("AXButton", "", "button"), ("AXLink", "", "link"), ("AXTextField", "", "text field"),
        ("AXTextField", "AXSearchField", "search field"), ("AXSearchField", "", "search field"),
        ("AXTextArea", "", "text area"), ("AXComboBox", "", "combo box"), ("AXCheckBox", "", "checkbox"),
        ("AXCheckBox", "AXSwitch", "switch"), ("AXRadioButton", "", "radio button"), ("AXRadioButton", "AXTabButton", "tab"),
        ("AXPopUpButton", "", "pop-up button"), ("AXMenuButton", "", "menu button"), ("AXMenuItem", "", "menu item"),
        ("AXMenuBarItem", "", "menu"), ("AXRow", "", "row"), ("AXStaticText", "", "text"), ("AXHeading", "", "heading"),
        ("AXImage", "", "image"), ("AXSlider", "", "slider"), ("AXDisclosureTriangle", "", "disclosure triangle"),
    ])
    func rolesInPlainWords(role: String, subrole: String, expected: String) {
        #expect(RoleNames.describe(role: role, subrole: subrole).name == expected)
    }

    @Test func whatEachKindIsGoodFor() {
        #expect(RoleNames.describe(role: "AXButton", subrole: "").kind == .press)
        #expect(RoleNames.describe(role: "AXLink", subrole: "").kind == .press)
        #expect(RoleNames.describe(role: "AXTextField", subrole: "").kind == .type)
        #expect(RoleNames.describe(role: "AXTextArea", subrole: "").kind == .type)
        #expect(RoleNames.describe(role: "AXStaticText", subrole: "").kind == .content)
        #expect(RoleNames.describe(role: "AXRow", subrole: "").kind == .row)
        #expect(RoleNames.describe(role: "AXGroup", subrole: "").kind == .container)
        #expect(RoleNames.describe(role: "AXScrollBar", subrole: "").kind == .skip)
    }

    @Test func passwordFieldsAreKnownByRoleOrSubrole() {
        for (role, subrole) in [("AXSecureTextField", ""), ("AXTextField", "AXSecureTextField")] {
            let info = RoleNames.describe(role: role, subrole: subrole)
            #expect(info.secure)
            #expect(info.name == "password field")
            #expect(info.kind == .type)
        }
        #expect(!RoleNames.describe(role: "AXTextField", subrole: "").secure)
    }

    @Test func unknownRolesGetReadableNamesAndAreNotListed() {
        let info = RoleNames.describe(role: "AXLevelMeterThing", subrole: "")
        #expect(info.name == "level meter thing")
        #expect(info.kind == .container)
    }

    @Test func windowButtonsAreMarkedAsDecoration() {
        #expect(RoleNames.describe(role: "AXButton", subrole: "AXCloseButton").windowChrome)
        #expect(!RoleNames.describe(role: "AXButton", subrole: "").windowChrome)
    }

    @Test func sheetsPopoversAndMenusTakeOver() {
        for role in ["AXSheet", "AXPopover", "AXMenu"] { #expect(RoleNames.describe(role: role, subrole: "").modal) }
        #expect(!RoleNames.describe(role: "AXGroup", subrole: "").modal)
    }
}

@Suite struct LabelTests {
    func label(_ n: FakeNode) -> String {
        Labels.label(for: n.info, role: RoleNames.describe(role: n.info.role, subrole: n.info.subrole))
    }

    func value(_ n: FakeNode) -> String {
        let role = RoleNames.describe(role: n.info.role, subrole: n.info.subrole)
        return Labels.value(for: n.info, role: role, label: Labels.label(for: n.info, role: role))
    }

    @Test func titleThenDescriptionThenPlaceholderThenHelp() {
        #expect(label(node("AXButton", title: "Send", description: "sends it", help: "tip")) == "Send")
        #expect(label(node("AXButton", description: "Search", help: "tip")) == "Search")
        #expect(label(node("AXTextField", placeholder: "Type a name", help: "tip")) == "Type a name")
        #expect(label(node("AXButton", help: "Reload this page")) == "Reload this page")
        #expect(label(node("AXButton")) == "")
    }

    @Test func textAndLinksAreNamedByTheirWords() {
        #expect(label(node("AXStaticText", value: "Hello there")) == "Hello there")
        #expect(label(node("AXLink", value: "Learn more")) == "Learn more")
        #expect(label(node("AXLink", title: "Docs", value: "https://example.com")) == "Docs")
    }

    @Test func aFieldsContentIsNotItsName() {
        // What is typed in a field is its value. Calling the field by it would be wrong the moment it changes.
        #expect(label(node("AXTextField", value: "ada@example.com")) == "")
        #expect(label(node("AXButton", value: "1")) == "")
    }

    @Test func windowButtonsGetNamesFromWhatTheyAre() {
        #expect(label(node("AXButton", subrole: "AXCloseButton")) == "Close window")
        #expect(label(node("AXButton", subrole: "AXMinimizeButton")) == "Minimize window")
    }

    @Test func labelsAreOneTidyLine() {
        #expect(Labels.clean("  Save \n  as\tPDF  ", limit: 120) == "Save as PDF")
        // Calculator's display begins with an invisible left-to-right mark.
        #expect(Labels.clean("\u{200E}42", limit: 120) == "42")
        let long = String(repeating: "word ", count: 60)
        let cut = Labels.clean(long, limit: 20)
        #expect(cut == "word word word word…")
        // An emoji made of several joined parts survives whole.
        #expect(Labels.clean("family 👨‍👩‍👧 here", limit: 120) == "family 👨‍👩‍👧 here")
    }

    @Test func valuesInPlainWords() {
        #expect(value(node("AXCheckBox", title: "Agree", value: "1")) == "on")
        #expect(value(node("AXCheckBox", title: "Agree", value: "0")) == "off")
        #expect(value(node("AXCheckBox", title: "Agree", value: "2")) == "mixed")
        #expect(value(node("AXRadioButton", subrole: "AXTabButton", title: "Inbox", value: "1")) == "selected")
        #expect(value(node("AXTextField", title: "Name", value: "Ada")) == "Ada")
        #expect(value(node("AXPopUpButton", title: "Colour", value: "Red")) == "Red")
        #expect(value(node("AXRow", selected: true)) == "selected")
        #expect(value(node("AXRow")) == "")
        #expect(value(node("AXHeading", title: "News", value: "2")) == "")
    }

    @Test func textDoesNotSayItsWordsTwice() {
        #expect(value(node("AXStaticText", value: "Hello there")) == "")
        #expect(value(node("AXLink", value: "Learn more")) == "")
    }

    @Test func aDocumentKeepsItsLines() {
        #expect(value(node("AXTextArea", value: "first line\nsecond line\n\n\nthird")) == "first line\nsecond line\nthird")
    }

    @Test func aPasswordIsNeverAValue() {
        #expect(value(node("AXSecureTextField", title: "Password", value: "hunter2")) == "")
        #expect(value(node("AXTextField", subrole: "AXSecureTextField", title: "Password", value: "hunter2")) == "")
        #expect(label(node("AXSecureTextField", title: "Password", value: "hunter2")) == "Password")
        // Not even when the field has no name of its own to fall back on.
        #expect(label(node("AXSecureTextField", value: "hunter2")) == "")
    }
}
