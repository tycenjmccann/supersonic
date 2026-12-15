// The finder's ranking on realistic snapshots: what a person says, and the
// thing they mean.
import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing

@testable import SuperSonicCore

private func winner(_ words: String, _ screen: ScreenSnapshot, _ purpose: TargetPurpose = .press) -> String {
    switch TargetFinder.choose(words, in: screen, for: purpose) {
    case .one(let match): return match.element.id
    case .several(let matches): return "tie:" + matches.map(\.element.id).joined(separator: ",")
    case .none: return "none"
    }
}

@Suite struct TargetFinderTests {
    @Test(arguments: [
        ("the Close button", "e8"), ("close", "e8"), ("Search button", "e3"), ("the search field", "e2"),
        ("second result", "e6"), ("the 2nd result", "e6"), ("first result", "e5"), ("last result", "e7"), ("top result", "e5"),
        ("result number three", "e7"), ("the third one", "e7"), ("Jev Park", "e6"), ("jevon tate", "e7"), ("Jev Okafor button", "e5"),
        ("e6", "e6"), ("E6", "e6"), ("handle e7", "e7"), ("element 5", "e5"),
    ])
    func directory(words: String, expected: String) {
        #expect(winner(words, Screens.directory) == expected, "\(words)")
    }

    @Test func aWordThatFitsTwoThingsEquallyIsATie() {
        // "search" is the field and the button: to press, the button is meant.
        #expect(winner("search", Screens.directory) == "e3")
        // For typing, only the field does.
        #expect(winner("search", Screens.directory, .type) == "e2")
        // "Jev" alone fits three results.
        #expect(winner("Jev", Screens.directory).hasPrefix("tie:e5,e6"))
    }

    @Test(arguments: [
        ("Downloads in the sidebar", "e8"), ("Documents in the sidebar", "e7"), ("sidebar Downloads", "e8"), ("Downloads on the left", "e8"),
        ("report.pdf", "e10"), ("the report file", "e10"), ("notes", "e12"), ("the back button", "e1"), ("second file", "e10"),
        ("Applications", "e5"), ("the search field", "e3"), ("first item in the sidebar", "e4"),
    ])
    func finder(words: String, expected: String) {
        #expect(winner(words, Screens.finder) == expected, "\(words)")
    }

    @Test func theSameNameInTwoPlacesIsATieUntilThePlaceIsSaid() {
        #expect(winner("Downloads", Screens.finder) == "tie:e9,e8")
        #expect(winner("the Downloads folder", Screens.finder) == "tie:e9,e8")
    }

    @Test(arguments: [
        ("the send button", "e1"), ("send", "e1"), ("Send Later", "e2"), ("attach", "e3"), ("subject field", "e5"), ("the To field", "e4"),
        ("message", "e6"), ("the message body", "e6"),
    ])
    func mail(words: String, expected: String) {
        #expect(winner(words, Screens.mail) == expected, "\(words)")
    }

    @Test func aButtonAndTheTextInsideItAreOneThing() {
        let ranked = TargetFinder.rank("send", in: Screens.mail)
        // The text "Send" (e7) sits inside the button (e1): only the button is offered.
        #expect(!ranked.contains { $0.element.id == "e7" })
        #expect(ranked.first?.element.id == "e1")
    }

    @Test(arguments: [
        ("7", "e6"), ("seven", "e6"), ("the seven button", "e6"), ("number seven", "e6"), ("plus", "e17"), ("+", "e17"), ("add", "e17"),
        ("times", "e9"), ("×", "e9"), ("minus", "e13"), ("divide", "e5"), ("÷", "e5"), ("equals", "e20"), ("=", "e20"),
        ("the equals button", "e20"), ("zero", "e18"), ("all clear", "e2"), ("5", "e11"), ("1", "e14"),
    ])
    func calculator(words: String, expected: String) {
        #expect(winner(words, Screens.calculator) == expected, "\(words)")
    }

    @Test(arguments: [
        ("first name field", "e2"), ("the last name field", "e3"), ("first name", "e2"), ("email", "e4"), ("the submit button", "e6"),
        ("the checkbox", "e5"), ("newsletter checkbox", "e5"), ("subscribe", "e5"), ("terms link", "e7"), ("second link", "e8"),
        ("the address bar", "e1"), ("privacy", "e8"),
    ])
    func form(words: String, expected: String) {
        #expect(winner(words, Screens.form) == expected, "\(words)")
    }

    @Test func typingPrefersTheFieldWithTheCursorWhenOnlyTheKindIsSaid() {
        #expect(winner("the text field", Screens.form, .type) == "e4")
        #expect(winner("the field", Screens.messages, .type) == "e5")
        #expect(winner("the message field", Screens.messages, .type) == "e5")
        #expect(winner("search field", Screens.messages, .type) == "e1")
    }

    @Test func twoThingsWithNearlyTheSameNameAreATie() {
        #expect(winner("delete", Screens.photos) == "tie:e1,e2")
        #expect(winner("the delete button", Screens.photos) == "tie:e1,e2")
        #expect(winner("delete photo", Screens.photos) == "e1")
        #expect(winner("delete album", Screens.photos) == "e2")
        // The very same name twice: a tie, unless the place settles it.
        #expect(winner("edit", Screens.photos) == "tie:e5,e6")
        #expect(winner("the edit button at the bottom", Screens.photos) == "e6")
        #expect(winner("edit in the top right", Screens.photos) == "e5")
    }

    @Test(arguments: [("the link", "e6"), ("more information", "e6"), ("More information link", "e6"), ("the heading", "e4"), ("back", "e1")])
    func safari(words: String, expected: String) {
        #expect(winner(words, Screens.safari) == expected, "\(words)")
    }

    @Test func nothingThatFitsIsNoMatch() {
        #expect(winner("the purple unicorn", Screens.directory) == "none")
        #expect(winner("e99", Screens.directory) == "none")
        #expect(winner("tenth result", Screens.directory) == "none")
        #expect(winner("the checkbox", Screens.directory) == "none")
        #expect(winner("it", Screens.directory) == "none")
        #expect(winner("", Screens.directory) == "none")
    }

    @Test func aWeakLikenessIsNotAMatch() {
        // Seen live: the user says "more information", the link reads "Learn more". Half the
        // words fit: not enough to press it on that alone (a picture settles it instead).
        var things = Screens.safari.elements
        things[5] = el(6, "link", "Learn more", 200, 340, 150, 20)
        let page = Screens.make("Safari", "com.apple.Safari", "Example Domain", things)
        #expect(winner("More information...", page) == "none")
        #expect((TargetFinder.rank("More information...", in: page).first?.score ?? 0) > 0.3)
        // Said with its kind, and being the only link, it is enough.
        #expect(winner("the more information link", page) == "e6")
    }

    @Test func aRunnerUpThatIsNearlyAsGoodMakesItATie() {
        // "Jev Park" is exactly one name and nearly the other: close enough to ask.
        let people = Screens.make("Directory", "x", "Directory", [
            el(1, "button", "Jev Park", 280, 286, 200, 24), el(2, "button", "Jev Parker", 280, 320, 200, 24), el(3, "button", "Ana Lima", 280, 354, 200, 24),
        ])
        let ranked = TargetFinder.rank("jev park", in: people)
        #expect(ranked.count == 2)
        #expect((ranked.at(0)?.score ?? 0) > (ranked.at(1)?.score ?? 9))
        #expect(winner("jev park", people) == "tie:e1,e2")
        #expect(winner("jev parker", people) == "tie:e2,e1")
        #expect(winner("ana lima", people) == "e3")
    }

    @Test func aMisheardLetterStillFinds() {
        #expect(winner("jevon tait", Screens.directory) == "e7")
        #expect(winner("aplications", Screens.finder) == "e5")
        #expect(winner("more informations", Screens.safari) == "e6")
    }

    @Test func aDisabledThingLosesAndAnInvisibleOneIsNotOffered() {
        // "Sign up with Apple" is disabled: it is found, but scores low enough to notice.
        let ranked = TargetFinder.rank("sign up with apple", in: Screens.form)
        #expect(ranked.first?.element.id == "e9")
        #expect((ranked.first?.score ?? 9) < (TargetFinder.rank("submit", in: Screens.form).first?.score ?? 0))
        // A thing with no size is not on screen.
        let hidden = Screens.make("App", "x", "W", [el(1, "button", "Ghost", 0, 0, 0, 0), el(2, "button", "Real", 10, 10, 50, 20)])
        #expect(winner("ghost", hidden) == "none")
        #expect(winner("e1", hidden) == "e1")  // a handle is a handle
    }

    @Test func scoresAreOrderedBestFirst() {
        let ranked = TargetFinder.rank("send", in: Screens.mail)
        #expect(ranked.map(\.score) == ranked.map(\.score).sorted(by: >))
        #expect(ranked.count >= 2)
        #expect((ranked.at(0)?.score ?? 0) - (ranked.at(1)?.score ?? 9) > TargetFinder.margin)
    }

    @Test func resultsAreFoundInAGridToo() {
        // Photos in a grid: same size, different left edges. "Third photo" counts across, then down.
        var things: [ScreenElement] = [el(9, "button", "Share", 900, 112, 60, 28)]
        for n in 0..<6 {
            let x = CGFloat(120 + (n % 3) * 210), y = CGFloat(160 + (n / 3) * 210)
            things.append(el(n + 1, "image", "IMG_\(n + 1)", x, y, 200, 200, press: true))
        }
        let grid = Screens.make("Photos", "x", "Library", things)
        #expect(winner("third photo", grid) == "e3")
        #expect(winner("fourth one", grid) == "e4")
        #expect(winner("last picture", grid) == "e6")
    }

    @Test func readingOrderIsRowsThenColumns() {
        let scattered = [el(1, "button", "c", 300, 102, 40, 20), el(2, "button", "a", 100, 100, 40, 20), el(3, "button", "d", 100, 200, 40, 20), el(4, "button", "b", 200, 98, 40, 20)]
        #expect(TargetFinder.readingOrder(scattered).map(\.label) == ["a", "b", "c", "d"])
    }
}

@Suite struct TargetQueryTests {
    @Test func parts() {
        let q = TargetQuery("the second Delete button in the toolbar")
        #expect(q.ordinal == 2)
        #expect(q.family == .button)
        #expect(q.region == .top)
        #expect(q.words == ["delete"])
    }

    @Test func handles() {
        #expect(TargetQuery("e12").handle == "e12")
        #expect(TargetQuery(" E 12 ").handle == "e12")
        #expect(TargetQuery("element 12").handle == "e12")
        #expect(TargetQuery("email").handle == nil)
        #expect(TargetQuery("e").handle == nil)
        #expect(TargetQuery("12").handle == nil)
    }

    @Test func wordsAreFoldedToOneSpelling() {
        #expect(TargetQuery("plus").words == ["add"])
        #expect(TargetQuery("seven").words == ["7"])
        #expect(TargetQuery("Café").words == ["cafe"])
        #expect(TargetQuery("the OK button").words == ["ok"])
    }

    @Test func places() {
        #expect(TargetQuery("Downloads in the sidebar").region == .left)
        #expect(TargetQuery("Share in the top right corner").region == [.top, .right])
        #expect(TargetQuery("the button at the bottom").region == .bottom)
        // "Back to top" is a name, not a place.
        #expect(TargetQuery("Back to top").region == [])
    }

    @Test func aLoneNounIsAKindOfThing() {
        #expect(TargetQuery("the button").family == .button)
        #expect(TargetQuery("the button").words.isEmpty)
        #expect(TargetQuery("the link").family == .link)
        #expect(TargetQuery("message").nounAsName == "message")
        #expect(TargetQuery("it").isEmpty)
    }
}
