// What the user is told when a drawing cannot be made: plain words, the fix,
// and short enough to be read aloud whole.
import Foundation

/// A drawing that could not be made.
public struct DrawError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    public let description: String

    public init(_ description: String) { self.description = SonicText.fit(description) }

    public var errorDescription: String? { description }
}

extension DrawError {
    static let noSubject = DrawError("Say what to draw.")
    static let noDrawing = DrawError("The model did not send a drawing. Ask again.")
    static let smallCanvas = DrawError("The space to draw in is too small. Make the window bigger, then ask again.")
    static let hugeCanvas = DrawError("The space to draw in is larger than any screen. Bring the drawing window to the front, then ask again.")
    static let unreadable = DrawError("Bedrock answered with data that could not be read. Try again in a moment.")
}
