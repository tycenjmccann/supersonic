// --dry: the real Mac is read (the Accessibility tree, a screenshot) but
// nothing is done to it. Every action is printed and reported as done, so
// the voice model carries on and its whole plan can be seen.
import CoreGraphics
import Foundation
import SuperSonicTypes

struct DryMac: MacControlling {
    let real: MacControlling
    let say: @Sendable (String) -> Void

    var permissions: MacPermissions { real.permissions }
    func snapshot() async -> ScreenSnapshot { await real.snapshot() }
    func screenshot(windowOnly: Bool) async throws -> Screenshot { try await real.screenshot(windowOnly: windowOnly) }

    func press(_ element: ScreenElement) async throws { say("would press \(element.id) \(element.role) \(element.label)") }
    func focus(_ element: ScreenElement) async throws { say("would put the cursor in \(element.id) \(element.role) \(element.label)") }
    func click(at point: CGPoint, count: Int, right: Bool) async throws {
        say("would click at \(Int(point.x)),\(Int(point.y))\(count > 1 ? " x\(count)" : "")\(right ? " (right)" : "")")
    }
    func type(_ text: String) async throws { say("would type \"\(text)\"") }
    func key(_ combo: String) async throws { say("would press \(combo)") }
    func scroll(dx: Int, dy: Int, at point: CGPoint?) async throws { say("would scroll \(dx),\(dy)") }
    func open(app name: String) async throws -> String {
        say("would open the app \(name)")
        return name
    }
    func open(url: URL) async throws { say("would open \(url.absoluteString)") }
}
