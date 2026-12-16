import Testing
@testable import MacControl

/// A terminal's text area holds hours of old lines. What counts is what is on screen now.
@Suite struct LongTextAreaTests {
    func value(_ info: AXNodeInfo) -> String {
        let role = RoleNames.describe(role: info.role, subrole: info.subrole)
        return Labels.value(for: info, role: role, label: Labels.label(for: info, role: role))
    }

    func area(value: String, visible: String = "", cursor: Double? = nil) -> AXNodeInfo {
        var info = AXNodeInfo()
        info.role = "AXTextArea"
        info.description = "shell"
        info.value = value
        info.visibleText = visible
        info.cursorInVisible = cursor
        return info
    }

    @Test func aLongTextAreaIsReportedByWhatIsOnScreen() {
        let old = String(repeating: "old line\n", count: 100)
        let shown = "Switch to the other model?\n❯ Yes\n  No"
        #expect(value(area(value: old + shown, visible: shown, cursor: 1)) == "Switch to the other model?\n❯ Yes\nNo")
    }

    @Test func withoutAVisiblePartItIsTheStartAsBefore() {
        let got = value(area(value: String(repeating: "word ", count: 100)))
        #expect(got.hasPrefix("word word") && got.hasSuffix("…") && got.count <= Labels.valueLimit + 1)
    }

    @Test func tooLongKeepsTheHalfTheCursorIsIn() {
        let shown = "first words " + String(repeating: "filler ", count: 400) + "last words"
        let atEnd = value(area(value: shown, visible: shown, cursor: 0.9))
        #expect(atEnd.hasPrefix("…") && atEnd.hasSuffix("last words"))
        #expect(atEnd.count <= Labels.areaLimit && atEnd.count > Labels.areaLimit - 10)
        let atStart = value(area(value: shown, visible: shown, cursor: 0.1))
        #expect(atStart.hasPrefix("first words") && atStart.hasSuffix("…"))
        // A cursor that is out of view says nothing: the start is kept, as for a document just opened.
        #expect(value(area(value: shown, visible: shown, cursor: nil)).hasPrefix("first words"))
    }

    @Test func ruledLinesShrink() {
        let shown = "Question\n" + String(repeating: "─", count: 80) + "\n❯ Yes"
        #expect(Labels.clean(shown, limit: 200, keepLines: true) == "Question\n───\n❯ Yes")
        // Letters and digits are never dropped, and a one-line label keeps its row of symbols.
        #expect(Labels.clean("1000000 aaaaaa", limit: 200, keepLines: true) == "1000000 aaaaaa")
        #expect(Labels.clean("------", limit: 200) == "------")
    }
}
