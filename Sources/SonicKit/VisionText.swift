// Words in and out of the vision model: the pointing prompt each model
// family answers best, reading a point out of its reply, and turning an
// answer into one plain line a voice can read.
import CoreGraphics
import Foundation
import SuperSonicTypes

enum VisionText {
    /// About two sentences; an answer for the ear, not a description of the screen.
    static let answerTokens = 160
    /// "[1234, 567]" is ten tokens; the rest is room for a model that says a few words first.
    static let pointTokens = 120

    /// Amazon Nova models answer on a 0 to 1000 grid whatever they are asked.
    /// Claude models answer in pixels of the image.
    static func answersOnGrid(_ model: String) -> Bool { model.lowercased().contains("nova") }

    /// A picture whose longer side is under this many pixels is small for an Amazon Nova model.
    static let smallPicture: CGFloat = 1000

    /// The words each family points best with. `space` is the size of the
    /// picture in the coordinates the model answers in.
    static func pointPrompt(_ target: String, space: CGSize, grid: Bool) -> String {
        let thing = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if grid {
            return "Find this in the screenshot: \(thing). Reply with only its center point as [x, y]. "
                + "If it is not in the screenshot, reply with only: none"
        }
        return "This screenshot is \(Int(space.width)) pixels wide and \(Int(space.height)) pixels high. "
            + "Find this in it: \(thing). Reply with its center point as [x, y] in pixels of the image and nothing else: "
            + "no words before or after. If it is not in the screenshot, reply with only: none"
    }

    private static let pair = try! NSRegularExpression(pattern: #"[\[(]\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*(?:,\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*)?[\])]"#)
    private static let number = try! NSRegularExpression(pattern: #"-?\d+(?:\.\d+)?"#)

    /// The point a reply names, in screen points; nil for "none", for a
    /// reply without a point, and for a point outside the picture.
    static func point(in reply: String, shot: Screenshot, space: CGSize) -> CGPoint? {
        guard space.width > 0, space.height > 0 else { return nil }
        let whole = NSRange(reply.startIndex..., in: reply)
        var values: [Double] = []
        if let match = pair.matches(in: reply, range: whole).last {
            // "[x, y]" or a box "[x1, y1, x2, y2]". The last one: a model that
            // reasons aloud first ends with its answer.
            values = (1...4).compactMap { Range(match.range(at: $0), in: reply).flatMap { Double(reply[$0]) } }
        } else {
            values = number.matches(in: reply, range: whole).compactMap { Range($0.range, in: reply).flatMap { Double(reply[$0]) } }
            guard values.count == 2 else { return nil }  // bare "x, y" and nothing else
        }
        var (x, y): (Double, Double)
        switch values.count {
        case 2: (x, y) = (values[0], values[1])
        case 4: (x, y) = ((values[0] + values[2]) / 2, (values[1] + values[3]) / 2)  // a box: take its middle
        default: return nil
        }
        let (width, height) = (Double(space.width), Double(space.height))
        guard (0...width).contains(x), (0...height).contains(y) else { return nil }
        return CGPoint(
            x: Double(shot.frame.minX) + x / width * Double(shot.frame.width),
            y: Double(shot.frame.minY) + y / height * Double(shot.frame.height))
    }

    /// The text of a Converse reply, and whether it was cut at the token cap.
    static func reply(_ data: Data) throws -> (text: String, cut: Bool) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let message = (object["output"] as? [String: Any])?["message"] as? [String: Any],
            let content = message["content"] as? [[String: Any]]
        else { throw SonicError(.retry, "Bedrock answered with data that could not be read. Try again in a moment.") }
        let text = content.compactMap { $0["text"] as? String }.joined(separator: " ")
        return (text, object["stopReason"] as? String == "max_tokens")
    }

    private static let markup: [(NSRegularExpression, String)] = [
        (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),  // [text](link)
        (#"(?m)^\s{0,3}(?:#{1,6}|>|[-*•]|\d{1,2}[.)])\s+"#, ""),  // headings, quotes, bullets, numbering
        (#"(\*\*|__)(.+?)\1"#, "$2"),  // bold
        (#"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])"#, "$1"),  // italics
        (#"`{1,3}"#, ""),  // code marks
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// One line of plain sentences: markdown stripped, whitespace collapsed.
    /// An answer cut at the token cap ends at its last whole sentence.
    static func plain(_ text: String, cut: Bool = false) -> String {
        var out = text
        for (pattern, template) in markup {
            out = pattern.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        out = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if cut, let last = out.last, !".!?".contains(last) {
            if let stop = out.lastIndex(where: { ".!?".contains($0) }), out.distance(from: out.startIndex, to: stop) >= out.count / 3 {
                out = String(out[...stop])
            } else {
                out += "…"
            }
        }
        return out
    }

    /// A failed Converse call in plain words, with the fix.
    static func explain(status: Int, body: Data, region: String, model: String) -> SonicError {
        let message = Scrub.errorText(body, limit: 160)
        let lower = message.lowercased()
        let name = model.count <= 60 ? model : "this model"
        if status == 404 || lower.contains("model identifier") || lower.contains("on-demand throughput") {
            return SonicError(
                .fatal, "Bedrock in \(region) does not offer the vision model '\(name)'. Choose another model or Region in the settings.")
        }
        if lower.contains("access to the model") || lower.contains("model access") {
            return SonicError(
                .fatal,
                "This AWS account cannot use \(name) yet. Open the Amazon Bedrock console, find it in the model catalog "
                    + "and request access, then try again.")
        }
        if status == 401 || status == 403 {
            return SonicError(
                .auth,
                "AWS refused the look at the screen. Check that the AWS sign-in has not expired (`aws sso login`) and "
                    + "that the identity is allowed the IAM action bedrock:InvokeModel on \(name).")
        }
        if status == 429 || lower.contains("too many") {
            return SonicError(.retry, "Bedrock is busy (too many requests for \(name)). Try again in a moment.")
        }
        if status >= 500 { return SonicError(.retry, "Bedrock had a problem (HTTP \(status)). Try again in a moment.") }
        return SonicError(.retry, "Bedrock rejected the look at the screen: \(message)")
    }
}
