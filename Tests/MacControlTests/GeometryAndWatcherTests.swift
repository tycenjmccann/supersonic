import CoreGraphics
import Foundation
import SuperSonicTypes
import Testing
@testable import MacControl

@Suite struct ShotGeometryTests {
    static let displays = ControllerTests.displays

    @Test func aWindowBelongsToTheDisplayThatShowsMostOfIt() {
        let onLeft = CGRect(x: -2094, y: -541, width: 230, height: 408)
        #expect(ShotGeometry.display(for: onLeft, among: Self.displays)?.id == 3)
        // Straddling two displays: 100 points on display 3, 300 on display 4.
        let straddling = CGRect(x: -784, y: -500, width: 400, height: 300)
        #expect(ShotGeometry.display(for: straddling, among: Self.displays)?.id == 4)
        // Nowhere: fall back to the main display.
        #expect(ShotGeometry.display(for: CGRect(x: 50_000, y: 50_000, width: 10, height: 10), among: Self.displays)?.id == 1)
        #expect(ShotGeometry.display(for: .zero, among: []) == nil)
    }

    @Test func theCropStaysOnTheDisplayAndOnWholePoints() {
        let display = Self.displays[1]
        let crop = ShotGeometry.crop(CGRect(x: -2700.4, y: -500.6, width: 300.9, height: 200.2), to: display)
        #expect(crop == CGRect(x: -2604, y: -501, width: 205, height: 201))
        #expect(ShotGeometry.crop(CGRect(x: 100, y: 100, width: 50, height: 50), to: display) == nil)
    }

    @Test func picturesAreNeverLongerThan1280AndNeverEnlarged() {
        // A whole 1920 x 1080 display.
        #expect(ShotGeometry.pixelSize(points: CGSize(width: 1920, height: 1080), scale: 1) == (1280, 720))
        // A Retina display of 1496 x 967 points is 2992 x 1934 pixels.
        #expect(ShotGeometry.pixelSize(points: CGSize(width: 1496, height: 967), scale: 2) == (1280, 827))
        // A small window on a Retina display keeps every pixel it has.
        #expect(ShotGeometry.pixelSize(points: CGSize(width: 230, height: 408), scale: 2) == (460, 816))
        // And is not blown up on a plain one.
        #expect(ShotGeometry.pixelSize(points: CGSize(width: 230, height: 408), scale: 1) == (230, 408))
        // A tall window is limited by its height.
        #expect(ShotGeometry.pixelSize(points: CGSize(width: 500, height: 2000), scale: 1) == (320, 1280))
    }

    @Test func aPixelMapsBackToItsScreenPointExactly() {
        // A display to the left and above the main one, scaled down to 1280 wide.
        let shot = Screenshot(jpeg: Data(), pixelSize: CGSize(width: 1280, height: 720), frame: CGRect(x: -2604, y: -1080, width: 1920, height: 1080))
        #expect(shot.screenPoint(forPixel: .zero) == CGPoint(x: -2604, y: -1080))
        #expect(shot.screenPoint(forPixel: CGPoint(x: 1280, y: 720)) == CGPoint(x: -684, y: 0))
        #expect(shot.screenPoint(forPixel: CGPoint(x: 640, y: 360)) == CGPoint(x: -1644, y: -540))
        #expect(shot.pixel(forScreenPoint: CGPoint(x: -1644, y: -540)) == CGPoint(x: 640, y: 360))
        #expect(shot.pixel(forScreenPoint: CGPoint(x: 10, y: 10)) == nil)
        // There and back for a point that is not on a round number.
        let p = CGPoint(x: -2203.5, y: -871.25)
        let back = shot.screenPoint(forPixel: shot.pixel(forScreenPoint: p)!)
        #expect(abs(back.x - p.x) < 0.001 && abs(back.y - p.y) < 0.001)
    }

    @Test func widthAndHeightScaleSeparately() {
        // A picture whose proportions were rounded: each axis must use its own ratio.
        let shot = Screenshot(jpeg: Data(), pixelSize: CGSize(width: 1280, height: 827), frame: CGRect(x: 0, y: 0, width: 1496, height: 967))
        let corner = shot.screenPoint(forPixel: CGPoint(x: 1280, y: 827))
        #expect(corner == CGPoint(x: 1496, y: 967))
    }
}

@Suite struct CoveredPointTests {
    let target: pid_t = 100
    let other: pid_t = 200
    let own: pid_t = 999
    let p = CGPoint(x: 50, y: 50)
    let big = CGRect(x: 0, y: 0, width: 400, height: 400)

    func covered(_ windows: [ListedWindow]) -> Bool {
        WindowList.isCovered(p, for: target, in: windows, own: own)
    }

    @Test func anotherAppsWindowOnTopCovers() {
        #expect(covered([ListedWindow(pid: other, layer: 0, frame: big), ListedWindow(pid: target, layer: 0, frame: big)]))
    }

    @Test func theTargetsOwnWindowOnTopDoesNot() {
        #expect(!covered([ListedWindow(pid: target, layer: 0, frame: big), ListedWindow(pid: other, layer: 0, frame: big)]))
    }

    @Test func superSonicsOwnWindowsDoNotCount() {
        #expect(!covered([ListedWindow(pid: own, layer: 0, frame: big), ListedWindow(pid: target, layer: 0, frame: big)]))
    }

    @Test func overlaysOnOtherLayersAreIgnored() {
        #expect(!covered([ListedWindow(pid: other, layer: 25, frame: big), ListedWindow(pid: target, layer: 0, frame: big)]))
    }

    @Test func theTargetsOpenMenuIsTheTargets() {
        // A menu of the target app, hanging over another app's window: clicking its item is fine.
        #expect(!covered([ListedWindow(pid: target, layer: 101, frame: big), ListedWindow(pid: other, layer: 0, frame: big)]))
    }

    @Test func aWindowElsewhereDoesNotCover() {
        #expect(!covered([ListedWindow(pid: other, layer: 0, frame: CGRect(x: 500, y: 500, width: 100, height: 100)), ListedWindow(pid: target, layer: 0, frame: big)]))
    }

    @Test func invisibleWindowsDoNotCover() {
        #expect(!covered([ListedWindow(pid: other, layer: 0, frame: big, alpha: 0), ListedWindow(pid: target, layer: 0, frame: big)]))
    }

    @Test func nothingThereIsNotCovered() {
        #expect(!covered([]))
    }
}

@Suite struct InputArbiterTests {
    func key(_ t: TimeInterval, escape: Bool = false, own: Bool = false, repeating: Bool = false) -> ObservedInput {
        ObservedInput(kind: .keyDown, time: t, own: own, isEscape: escape, isRepeat: repeating)
    }

    func move(_ t: TimeInterval, _ distance: CGFloat, own: Bool = false) -> ObservedInput {
        ObservedInput(kind: .mouseMove, time: t, own: own, distance: distance)
    }

    @Test func escTwiceWithinASecond() {
        var arbiter = InputArbiter()
        #expect(!arbiter.observe(key(10, escape: true)).contains(.escapeTwice))
        #expect(arbiter.observe(key(10.6, escape: true)).contains(.escapeTwice))
    }

    @Test func escTwiceTooFarApartIsNothing() {
        var arbiter = InputArbiter()
        _ = arbiter.observe(key(10, escape: true))
        #expect(!arbiter.observe(key(11.2, escape: true)).contains(.escapeTwice))
        // But that second press starts a new pair.
        #expect(arbiter.observe(key(11.9, escape: true)).contains(.escapeTwice))
    }

    @Test func aThirdEscDoesNotFireAgainAtOnce() {
        var arbiter = InputArbiter()
        _ = arbiter.observe(key(10, escape: true))
        #expect(arbiter.observe(key(10.2, escape: true)).contains(.escapeTwice))
        #expect(!arbiter.observe(key(10.4, escape: true)).contains(.escapeTwice))
        #expect(arbiter.observe(key(10.6, escape: true)).contains(.escapeTwice))
    }

    @Test func holdingEscIsOnePress() {
        var arbiter = InputArbiter()
        _ = arbiter.observe(key(10, escape: true))
        for i in 1...20 { #expect(arbiter.observe(key(10 + Double(i) * 0.03, escape: true, repeating: true)).isEmpty) }
    }

    @Test func anotherKeyInBetweenBreaksThePair() {
        var arbiter = InputArbiter()
        _ = arbiter.observe(key(10, escape: true))
        _ = arbiter.observe(key(10.2))
        #expect(!arbiter.observe(key(10.4, escape: true)).contains(.escapeTwice))
    }

    @Test func ourOwnInputIsNeverTheUsers() {
        var arbiter = InputArbiter()
        #expect(arbiter.observe(key(10, escape: true, own: true)).isEmpty)
        #expect(arbiter.observe(key(10.1, escape: true, own: true)).isEmpty)
        #expect(arbiter.observe(move(10.2, 500, own: true)).isEmpty)
        #expect(arbiter.observe(ObservedInput(kind: .mouseDown, time: 10.3, own: true)).isEmpty)
        #expect(arbiter.observe(ObservedInput(kind: .scroll, time: 10.4, own: true)).isEmpty)
        // And our own Esc does not count towards the user's pair.
        #expect(!arbiter.observe(key(10.5, escape: true)).contains(.escapeTwice))
    }

    @Test func theUsersKeysClicksAndScrollsAreActivity() {
        var arbiter = InputArbiter()
        #expect(arbiter.observe(key(1)) == [.activity(.keyboard)])
        #expect(arbiter.observe(ObservedInput(kind: .mouseDown, time: 2)) == [.activity(.mouse)])
        #expect(arbiter.observe(ObservedInput(kind: .scroll, time: 3)) == [.activity(.scroll)])
    }

    @Test func aBumpedDeskIsNotTheUserTakingOver() {
        var arbiter = InputArbiter()
        // Three points of jitter.
        #expect(arbiter.observe(move(1.00, 1)).isEmpty)
        #expect(arbiter.observe(move(1.01, 1)).isEmpty)
        #expect(arbiter.observe(move(1.02, 1)).isEmpty)
        // Slow drift, a point every second: never adds up.
        for i in 0..<30 { #expect(arbiter.observe(move(2 + Double(i), 1)).isEmpty) }
        // A real movement.
        var signals: [InputArbiter.Signal] = []
        for i in 0..<10 { signals += arbiter.observe(move(40 + Double(i) * 0.01, 3)) }
        #expect(signals == [.activity(.mouse)])
    }

    @Test func activityIsNotReportedAHundredTimesASecond() {
        var arbiter = InputArbiter()
        var count = 0
        for i in 0..<100 { count += arbiter.observe(key(5 + Double(i) * 0.01)).count }
        #expect(count >= 4 && count <= 6)
    }

    @Test func theWindowCanBeSet() {
        var arbiter = InputArbiter()
        arbiter.escapeWindow = 0.3
        _ = arbiter.observe(key(10, escape: true))
        #expect(!arbiter.observe(key(10.5, escape: true)).contains(.escapeTwice))
    }
}

@Suite struct InputWatcherEventTests {
    /// Real key and mouse events, built here and handed to the watcher's reader. Nothing is posted.
    func keyDown(_ code: CGKeyCode, tagged: Bool = false, repeating: Bool = false) -> CGEvent? {
        guard let ev = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return nil }
        if tagged { ev.setIntegerValueField(.eventSourceUserData, value: InputWatcher.eventTag) }
        if repeating { ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return ev
    }

    @Test func onlyWhetherAKeyIsEscIsRead() throws {
        let escape = try #require(keyDown(53))
        let letter = try #require(keyDown(0))
        let otherLetter = try #require(keyDown(7))
        let a = try #require(InputWatcherCore.observe(.keyDown, escape, time: 1))
        let b = try #require(InputWatcherCore.observe(.keyDown, letter, time: 1))
        let c = try #require(InputWatcherCore.observe(.keyDown, otherLetter, time: 1))
        #expect(a.isEscape && !b.isEscape)
        // Two different letters look the same to the watcher: which key it was is not kept.
        #expect(c == b)
    }

    @Test func ourTagAndKeyRepeatAreRecognised() throws {
        let taggedEvent = try #require(keyDown(53, tagged: true))
        let heldEvent = try #require(keyDown(53, repeating: true))
        let plainEvent = try #require(keyDown(53))
        let tagged = try #require(InputWatcherCore.observe(.keyDown, taggedEvent, time: 1))
        let held = try #require(InputWatcherCore.observe(.keyDown, heldEvent, time: 1))
        let plain = try #require(InputWatcherCore.observe(.keyDown, plainEvent, time: 1))
        #expect(tagged.own && !plain.own)
        #expect(held.isRepeat && !plain.isRepeat)
    }

    @Test func theWatcherCallsBackOnEscTwiceAndOnActivity() throws {
        final class Box: @unchecked Sendable { var escapes = 0; var activity: [InputWatcher.Activity] = [] }
        let box = Box()
        let watcher = InputWatcher()
        watcher.onEscapeTwice = { box.escapes += 1 }
        watcher.onUserActivity = { box.activity.append($0) }
        let escape = try #require(keyDown(53))
        let ours = try #require(keyDown(53, tagged: true))
        watcher.handle(.keyDown, escape)
        watcher.handle(.keyDown, escape)
        #expect(box.escapes == 1)
        #expect(box.activity == [.keyboard])
        // Our own: silence.
        watcher.handle(.keyDown, ours)
        watcher.handle(.keyDown, ours)
        #expect(box.escapes == 1)
        #expect(!watcher.isRunning)
    }

    @Test func everyEventWePostCarriesTheTag() {
        #expect(InputWatcher.eventTag != 0)
        // The system's own events carry zero here; ours must differ from anything that small.
        #expect(InputWatcher.eventTag > 0xFFFF)
    }
}

@Suite struct PressPlanTests {
    @Test func aButtonIsPressedThenClicked() {
        #expect(PressPlan.steps(role: "AXButton", subrole: "", actions: ["AXPress"], canSelect: false) == [.action("AXPress"), .click])
    }

    @Test func somethingWithNoActionsIsClicked() {
        #expect(PressPlan.steps(role: "AXButton", subrole: "", actions: [], canSelect: false) == [.click])
        #expect(PressPlan.steps(role: "AXGroup", subrole: "", actions: [], canSelect: true) == [.click])
    }

    @Test func aTextFieldIsFocusedNeverConfirmed() {
        // "Confirm" on a field is Return: it would submit the form.
        let steps = PressPlan.steps(role: "AXTextField", subrole: "", actions: ["AXConfirm", "AXShowMenu"], canSelect: false)
        #expect(steps == [.focus, .click])
        #expect(PressPlan.steps(role: "AXSecureTextField", subrole: "", actions: ["AXConfirm"], canSelect: false) == [.focus, .click])
    }

    @Test func aMenuItemIsPressedElsePicked() {
        #expect(PressPlan.steps(role: "AXMenuItem", subrole: "", actions: ["AXPick", "AXPress", "AXCancel"], canSelect: false) == [.action("AXPress"), .action("AXPick"), .click])
        #expect(PressPlan.steps(role: "AXMenuItem", subrole: "", actions: ["AXPick"], canSelect: false) == [.action("AXPick"), .click])
    }

    @Test func aPopUpShowsItsMenu() {
        #expect(PressPlan.steps(role: "AXPopUpButton", subrole: "", actions: ["AXShowMenu"], canSelect: false) == [.action("AXShowMenu"), .click])
        #expect(PressPlan.steps(role: "AXMenuBarItem", subrole: "", actions: ["AXPress", "AXShowMenu"], canSelect: false).first == .action("AXPress"))
    }

    @Test func aLinkNeverGetsItsRightClickMenu() {
        let steps = PressPlan.steps(role: "AXLink", subrole: "", actions: ["AXShowMenu", "AXPress"], canSelect: false)
        #expect(steps == [.action("AXPress"), .click])
        #expect(PressPlan.steps(role: "AXLink", subrole: "", actions: ["AXShowMenu"], canSelect: false) == [.click])
    }

    @Test func aRowIsSelected() {
        #expect(PressPlan.steps(role: "AXRow", subrole: "", actions: [], canSelect: true) == [.select, .click])
        #expect(PressPlan.steps(role: "AXRow", subrole: "", actions: [], canSelect: false) == [.click])
        #expect(PressPlan.steps(role: "AXRow", subrole: "", actions: ["AXPress"], canSelect: true) == [.action("AXPress"), .select, .click])
    }

    @Test func confirmAndOpenAreLastResortsBeforeTheMouse() {
        #expect(PressPlan.steps(role: "AXDockItem", subrole: "", actions: ["AXOpen", "AXConfirm"], canSelect: false) == [.action("AXConfirm"), .action("AXOpen"), .click])
    }
}

@Suite struct WebAccessTests {
    @Test func electronAppsGetTheirOwnSwitch() {
        #expect(WebAccess.attribute(bundleID: "com.example.chat", frameworks: ["Electron Framework.framework", "Squirrel.framework"]) == "AXManualAccessibility")
    }

    @Test(arguments: ["com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac", "com.brave.Browser", "org.mozilla.firefox"])
    func browsersGetTheScreenReaderSwitch(bundle: String) {
        #expect(WebAccess.attribute(bundleID: bundle, frameworks: []) == "AXEnhancedUserInterface")
    }

    @Test func appsBuiltOnChromiumAreRecognisedByWhatTheyShip() {
        #expect(WebAccess.attribute(bundleID: "com.example.player", frameworks: ["Chromium Embedded Framework.framework"]) == "AXEnhancedUserInterface")
    }

    @Test func safariIsLeftAloneBecauseItNeedsNoAsking() {
        #expect(WebAccess.attribute(bundleID: "com.apple.Safari", frameworks: []) == nil)
    }

    @Test func ordinaryAppsAreLeftAlone() {
        #expect(WebAccess.attribute(bundleID: "com.apple.TextEdit", frameworks: []) == nil)
        #expect(WebAccess.attribute(bundleID: "com.apple.finder", frameworks: ["Sparkle.framework"]) == nil)
    }
}
