// The contracts for drawing: a model decides the strokes, the Mac module
// drags the pointer along them in whatever canvas is in front. As in
// Contracts.swift, each module implements one of these and depends only on
// this file.
import CoreGraphics
import Foundation

/// Draws with the mouse in the window in front.
public protocol MacDrawing: Sendable {
    /// Drag the pointer along each stroke in turn: the button goes down at a
    /// stroke's first point and up after its last. Points are screen points,
    /// origin at the top left of the main display. A stroke of one point is a dot.
    func draw(_ strokes: [[CGPoint]]) async throws
}

/// Decides the strokes of a drawing: a model on Amazon Bedrock.
public protocol StrokeArtist: Sendable {
    /// The strokes of a simple line drawing of the subject, fitted inside
    /// `canvas` (screen points), in the order a person would draw them.
    func strokes(for subject: String, in canvas: CGRect) async throws -> [[CGPoint]]
}

/// What the draw tool needs. An agent built without it cannot draw.
public struct DrawParts: Sendable {
    public let artist: StrokeArtist
    public let hand: MacDrawing

    public init(artist: StrokeArtist, hand: MacDrawing) {
        self.artist = artist
        self.hand = hand
    }
}
