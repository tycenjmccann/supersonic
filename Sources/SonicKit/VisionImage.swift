// What each model family does to a picture before it looks at it, so that
// the point it answers with can be put back on the screen.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum VisionImage {
    /// The size a Claude model looks at: an image within its limits is not
    /// resized; a larger one is scaled down first, and the pixels it answers
    /// in are pixels of that smaller image. An image costs
    /// ceil(w / 28) * ceil(h / 28) visual tokens, and for screenshots it is
    /// usually that count, not the long edge, that decides the size.
    static func claudeSize(width: Int, height: Int, maxEdge: Int, maxTokens: Int) -> (width: Int, height: Int) {
        func tiles(_ pixels: Int) -> Int { (pixels + 27) / 28 }
        func fits(_ w: Int, _ h: Int) -> Bool {
            tiles(w) * 28 <= maxEdge && tiles(h) * 28 <= maxEdge && tiles(w) * tiles(h) <= maxTokens
        }
        guard width > 0, height > 0, !fits(width, height) else { return (width, height) }
        if height > width {
            let turned = claudeSize(width: height, height: width, maxEdge: maxEdge, maxTokens: maxTokens)
            return (turned.height, turned.width)
        }
        let aspect = Double(width) / Double(height)
        // Exact halves go to the even neighbour, as the service rounds them.
        func other(_ w: Int) -> Int { max(Int((Double(w) / aspect).rounded(.toNearestOrEven)), 1) }
        var (low, high) = (1, width)  // low always fits; high never does
        while low + 1 < high {
            let middle = (low + high) / 2
            if fits(middle, other(middle)) { low = middle } else { high = middle }
        }
        return (low, other(low))
    }

    private static let version = try! NSRegularExpression(pattern: #"claude-(?:[a-z]+-)?(\d+)(?:-(\d{1,2})(?!\d))?"#)

    /// The long edge and the visual tokens a Claude model takes an image at:
    /// 2576 px and 4784 tokens from Claude 4.7 on, 1568 and 1568 before.
    static func claudeLimits(model: String) -> (edge: Int, tokens: Int) {
        let name = model.lowercased()
        guard let match = version.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
            let major = Range(match.range(at: 1), in: name).flatMap({ Int(name[$0]) })
        else { return (1568, 1568) }  // unknown: the smaller size is right for both tiers once the image fits it
        let minor = Range(match.range(at: 2), in: name).flatMap { Int(name[$0]) } ?? 0
        return major > 4 || (major == 4 && minor >= 7) ? (2576, 4784) : (1568, 1568)
    }

    /// The same picture with `factor` times the pixels each way. Amazon Nova
    /// models point badly on small pictures (a window at 1x) and well on the
    /// same picture enlarged.
    static func enlarged(_ jpeg: Data, by factor: Int) -> Data? {
        guard factor > 1, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let context = CGContext(
                data: nil, width: image.width * factor, height: image.height * factor, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width * factor, height: image.height * factor))
        let out = NSMutableData()
        guard let scaled = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }
}
