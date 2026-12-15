// Checks of where things go: the highlight across several displays, some
// at negative coordinates, and the display's own remembered place.
import CoreGraphics
import Foundation

extension SelfTest {
    /// Four displays, the way AppKit would report them: the primary one,
    /// one to its left (negative x), one above it (which is negative y in
    /// the contract's top-left coordinates) and one to the right, lower down.
    static let fourDisplays = ScreenLayout(frames: [
        CGRect(x: 0, y: 0, width: 1728, height: 1117),
        CGRect(x: -1920, y: 100, width: 1920, height: 1080),
        CGRect(x: 200, y: 1117, width: 2560, height: 1440),
        CGRect(x: 1728, y: -500, width: 1280, height: 800),
    ])

    static func screens(_ t: inout TestLog) {
        t.group("displays")
        let layout = fourDisplays
        t.equal(layout.appKit(fromTopLeft: CGRect(x: 100, y: 50, width: 80, height: 30)), CGRect(x: 100, y: 1037, width: 80, height: 30), "y is flipped about the primary display's height")
        let samples = [
            CGRect(x: 100, y: 50, width: 80, height: 30), CGRect(x: -1000, y: 200, width: 100, height: 40),
            CGRect(x: 300, y: -1000, width: 80, height: 30), CGRect(x: 2000, y: 1000, width: 100, height: 40),
        ]
        for (index, target) in samples.enumerated() {
            let appKit = layout.appKit(fromTopLeft: target)
            t.equal(layout.topLeft(fromAppKit: appKit), target, "display \(index): there and back gives the same rectangle")
            t.check(layout.frames[index].contains(appKit), "display \(index): a target on it lands inside its frame (\(appKit))")
            t.equal(layout.display(showing: appKit), index, "display \(index): is the one that shows it")

            guard let placement = HighlightPlacement(target: target, layout: layout) else {
                t.check(false, "display \(index): a highlight is placed")
                continue
            }
            t.equal(placement.display, index, "display \(index): the highlight is on it")
            t.check(placement.window.contains(appKit), "display \(index): the highlight window surrounds the target")
            // The outline, moved from window coordinates (top-left origin) back to the screen, must sit on the target.
            let outline = CGRect(
                x: placement.window.minX + placement.outline.minX, y: placement.window.maxY - placement.outline.maxY,
                width: placement.outline.width, height: placement.outline.height)
            t.equal(outline, appKit.insetBy(dx: -HighlightPlacement.breathing, dy: -HighlightPlacement.breathing), "display \(index): the outline hugs the target")
        }

        t.equal(layout.display(containing: CGPoint(x: -10, y: 500)), 1, "a point at negative x is on the left display")
        t.equal(layout.display(containing: CGPoint(x: 500, y: 2000)), 2, "a point above the primary display is on the upper display")
        t.equal(layout.display(containing: CGPoint(x: 2000, y: -100)), 3, "a point below and right is on the lower right display")
        t.equal(layout.display(containing: CGPoint(x: -5000, y: 600)), 1, "a point on no display gets the nearest one")
        t.equal(ScreenLayout(frames: []).display(containing: .zero), nil, "no displays, no answer")
        t.equal(layout.display(showing: CGRect(x: 1700, y: 100, width: 200, height: 50)), 3, "a rectangle across two displays belongs to the one showing more of it")

        // Targets that need care.
        let tiny = HighlightPlacement(target: CGRect(x: 400, y: 300, width: 6, height: 6), layout: layout)
        t.equal(tiny?.outline.size, CGSize(width: HighlightPlacement.minimumSide, height: HighlightPlacement.minimumSide), "a tiny target gets an outline big enough to see")
        if let tiny {
            let centre = CGPoint(x: tiny.window.minX + tiny.outline.midX, y: tiny.window.maxY - tiny.outline.midY)
            t.equal(centre, CGPoint(x: 403, y: 1117 - 303), "and it stays centred on the target")
        }
        let hanging = HighlightPlacement(target: CGRect(x: 1600, y: 1000, width: 400, height: 300), layout: layout)
        t.check(hanging != nil, "a target hanging off its display is still highlighted")
        if let hanging {
            let visible = hanging.window.insetBy(dx: HighlightPlacement.margin, dy: HighlightPlacement.margin)
            t.check(layout.frames[hanging.display].contains(visible), "but only the part that can be seen is outlined (\(visible))")
        }
        t.check(HighlightPlacement(target: CGRect(x: 9000, y: 9000, width: 50, height: 20), layout: layout) == nil, "a target on no display gets no highlight")
        t.check(HighlightPlacement(target: CGRect(x: 10, y: 10, width: 0, height: 20), layout: layout) == nil, "an empty target gets no highlight")
        t.check(HighlightPlacement(target: .null, layout: layout) == nil, "a null target gets no highlight")
        t.check(HighlightPlacement(target: .infinite, layout: layout) == nil, "an infinite target gets no highlight")
        t.check(HighlightPlacement(target: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), layout: layout) == nil, "a not-a-number target gets no highlight")
    }

    static func mouse(_ t: inout TestLog) {
        t.group("clicks on the display")
        func takes(over: Bool, rested: Double, acting: Bool = false, dragging: Bool = false) -> Bool {
            HUDMouseRule.takesClicks(pointerOverCard: over, restedFor: rested, acting: acting, dragging: dragging)
        }
        t.check(!takes(over: false, rested: 0), "with the pointer elsewhere, clicks go through")
        t.check(!takes(over: true, rested: 0), "a click that arrives with the pointer (the agent's) goes through")
        t.check(!takes(over: true, rested: 0.05), "and so does one a blink later")
        t.check(takes(over: true, rested: 0.2), "once a person rests the pointer on it, the display takes clicks")
        t.check(!takes(over: true, rested: 5, acting: true), "never while SuperSonic is acting on the Mac")
        t.check(takes(over: false, rested: 0, acting: true, dragging: true), "a drag in progress is never cut off")
        let window = CGRect(x: -500, y: 300, width: 452, height: 230)
        t.equal(HUDMouseRule.onScreen(CGRect(x: 22, y: 22, width: 408, height: 68), window: window), CGRect(x: -478, y: 440, width: 408, height: 68), "a piece measured from the top of the window is found on screen")
    }

    static func linger(_ t: inout TestLog) {
        t.group("the highlight stays a moment")
        let button = CGRect(x: 100, y: 200, width: 80, height: 30)
        let other = CGRect(x: 500, y: 600, width: 40, height: 40)
        var linger = HighlightLinger()
        t.equal(linger.visible(at: 0), nil, "nothing to begin with")
        linger.update(target: button, running: true, now: 10)
        t.equal(linger.visible(at: 10), button, "a target is highlighted at once")
        t.equal(linger.expires, nil, "and stays for as long as the agent keeps it")
        // The tool ends a tenth of a second later and the agent clears the target.
        linger.update(target: nil, running: true, now: 10.1)
        t.equal(linger.visible(at: 10.1), button, "cleared by the agent, it is still shown")
        t.equal(linger.visible(at: 10.9), button, "and still shown most of a second later, long enough to see")
        t.equal(linger.visible(at: 10.1 + HighlightLinger.seconds), nil, "then it goes")
        t.equal(linger.expires, 10.1 + HighlightLinger.seconds, "the moment to look again is known")
        linger.update(target: nil, running: true, now: 10.5)
        t.equal(linger.expires, 10.1 + HighlightLinger.seconds, "hearing 'no target' again does not make it stay longer")

        linger.update(target: other, running: true, now: 10.6)
        t.equal(linger.visible(at: 10.6), other, "a new target takes over at once, without waiting for the old one to go")
        t.equal(linger.expires, nil, "and is live again")
        linger.update(target: nil, running: true, now: 10.7)
        linger.update(target: nil, running: false, now: 10.75)
        t.equal(linger.visible(at: 10.75), nil, "when the session stops, nothing lingers")
        linger.update(target: nil, running: true, now: 11)
        t.equal(linger.visible(at: 11), nil, "and nothing comes back")
    }

    static func placement(_ t: inout TestLog) {
        t.group("the display's place")
        let visible = CGRect(x: 0, y: 0, width: 1728, height: 1050)
        let pill = HUDMetrics.pill
        let margin = HUDPlacement.margin

        let top = HUDPlacement(anchor: .topCenter).pillFrame(visible: visible)
        t.equal(top.midX, visible.midX, "top centre is centred")
        t.equal(top.maxY, visible.maxY - margin, "top centre sits under the top edge")
        let corner = HUDPlacement(anchor: .bottomRight).pillFrame(visible: visible)
        t.equal(corner.maxX, visible.maxX - margin, "bottom right sits against the right edge")
        t.equal(corner.minY, visible.minY + margin, "and above the bottom edge")
        t.equal(corner.size, pill, "the pill keeps its size")
        for anchor in HUDAnchor.allCases where anchor != .custom {
            let frame = HUDPlacement(anchor: anchor).pillFrame(visible: visible)
            t.check(visible.contains(frame), "\(anchor.rawValue) is wholly on the screen")
        }

        t.check(HUDPlacement(anchor: .topLeft).captionsBelow, "at the top, captions hang below the pill")
        t.check(!HUDPlacement(anchor: .bottomLeft).captionsBelow, "at the bottom, captions stand above it")

        // The window and the pill inside it.
        for below in [true, false] {
            let window = HUDPlacement.windowFrame(pill: top, captionsBelow: below)
            t.equal(window.size, HUDMetrics.window, "the window has its fixed size")
            t.equal(HUDPlacement.pillFrame(window: window, captionsBelow: below), top, "the pill is found again inside its window (captions \(below ? "below" : "above"))")
            let captions = below ? window.minY : window.maxY
            t.check(below ? captions < top.minY : captions > top.maxY, "the caption space is on the right side of the pill")
        }

        // Dragged somewhere, then opened again.
        let dragged = CGRect(x: 900, y: 400, width: pill.width, height: pill.height)
        let custom = HUDPlacement.custom(pill: dragged, visible: visible)
        t.equal(custom.anchor, .custom, "a drag makes the place custom")
        let again = custom.pillFrame(visible: visible)
        t.check(abs(again.minX - dragged.minX) < 0.01 && abs(again.minY - dragged.minY) < 0.01, "it opens again exactly where it was left (\(again.origin))")
        t.check(!custom.captionsBelow, "dragged into the lower half, captions stand above")
        t.check(HUDPlacement.custom(pill: CGRect(x: 900, y: 900, width: pill.width, height: pill.height), visible: visible).captionsBelow, "dragged into the upper half, captions hang below")

        // The same place on another screen: same spot relative to that screen, wholly on it.
        let other = CGRect(x: -1920, y: 100, width: 1920, height: 1055)
        let moved = custom.pillFrame(visible: other)
        t.check(other.contains(moved), "on another screen it is wholly on that screen (\(moved))")
        let fraction = (moved.minX - other.minX) / (other.width - pill.width)
        t.check(abs(fraction - custom.unit.x) < 0.001, "at the same place relative to the screen")

        let offEdge = HUDPlacement.custom(pill: CGRect(x: visible.maxX - 100, y: -40, width: pill.width, height: pill.height), visible: visible)
        t.check(visible.contains(offEdge.pillFrame(visible: visible)), "dragged half off the screen, it comes back wholly on it")
        let narrow = CGRect(x: 0, y: 0, width: 300, height: 600)
        t.equal(HUDPlacement(anchor: .topRight).pillFrame(visible: narrow).minX, narrow.minX + margin, "a screen narrower than the pill does not push it off the left edge")
    }
}
