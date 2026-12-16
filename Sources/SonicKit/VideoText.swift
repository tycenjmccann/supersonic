// Words in and out of the video model: the request it is sent, reading the
// stretches of the video out of its reply, and a failed call in plain words.
import Foundation
import SuperSonicTypes

enum VideoText {
    /// No request is answered with more stretches than this.
    static let mostMoments = 10
    /// One sentence about a stretch is cut to this many characters.
    static let sentenceLength = 200

    /// How many stretches to ask for: at least one, at most `mostMoments`.
    static func count(_ asked: Int) -> Int { min(max(asked, 1), mostMoments) }

    /// The request as the model gets it: the ask as it was said, then how to
    /// answer. The same words for one stretch as for several: asked for "the
    /// one stretch that answers this best", the model answered a request
    /// that nothing fits with the whole video (3 of 4 calls).
    static func prompt(_ ask: String, count: Int) -> String {
        "\(ask.trimmingCharacters(in: .whitespacesAndNewlines))\n\nReturn the stretches of the video that answer this, best first, at most "
            + "\(count). Give the start and end of each in seconds from the start of the video, and say in one sentence what happens "
            + "in it. Return an empty list if nothing in the video fits."
    }

    /// The form the answer must take: a list of stretches, each with its
    /// start and end in seconds and one sentence.
    static let answerForm: JSONValue = [
        "type": "json_schema",
        "jsonSchema": [
            "type": "object",
            "properties": [
                "moments": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "start": ["type": "timestamp", "format": "seconds"], "end": ["type": "timestamp", "format": "seconds"],
                            "what": ["type": "string"],
                        ],
                        "required": ["start", "end", "what"],
                    ],
                ]
            ],
            "required": ["moments"],
        ],
    ]

    /// Room for the answer: about a hundred tokens a stretch, and never
    /// under the 512 the model takes as its least.
    static func tokens(for count: Int) -> Int { max(512, 200 + 120 * count) }

    // MARK: Reading the reply

    /// The stretches in an InvokeModel reply, in the order the model gave
    /// them, at most `count`. An empty list when the model found none.
    /// Throws when the reply holds no list at all.
    static func moments(in reply: Data, atMost count: Int) throws -> [VideoMoment] {
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any], let message = object["message"] as? String else {
            throw VideoError("Bedrock answered with data that could not be read. Try again in a moment.")
        }
        guard let found = stretches(in: message) else {
            throw VideoError("The video model answered in a form that could not be read. Try again in a moment.")
        }
        return Array(found.compactMap(moment).prefix(max(count, 0)))
    }

    /// The list of stretches in what the model wrote, as it wrote them. The
    /// whole text is tried first. A model may also put words around the
    /// JSON, or be cut off in the middle of it: then the first list in the
    /// text is taken, or else every whole stretch in it. Nil when there is
    /// no list and no stretch.
    static func stretches(in message: String) -> [JSONValue]? {
        if let whole = JSONValue(json: message), let list = list(whole) { return list }
        let text = Array(message.utf8)
        var found: [JSONValue] = []
        var index = 0
        while index < text.count {
            guard text[index] == UInt8(ascii: "{") || text[index] == UInt8(ascii: "["), let end = closing(of: index, in: text),
                let value = JSONValue(json: String(decoding: text[index...end], as: UTF8.self))
            else {
                index += 1
                continue
            }
            if isStretch(value) {  // one stretch of a list that was cut off
                found.append(value)
                index = end + 1
            } else if let list = list(value) {  // the whole answer, inside other words
                return list
            } else {
                index += 1  // something wrapped around the answer: look inside it
            }
        }
        return found.isEmpty ? nil : found
    }

    private static func isStretch(_ value: JSONValue) -> Bool { value["start"] != nil || value["end"] != nil }

    /// The list a parsed answer holds: under `moments`, or the answer itself when it is a list of stretches or one stretch.
    private static func list(_ value: JSONValue) -> [JSONValue]? {
        if let list = value["moments"]?.array { return list }
        if let list = value.array, list.allSatisfy({ $0["start"] != nil || $0["end"] != nil || $0["what"] != nil }) { return list }
        return isStretch(value) ? [value] : nil
    }

    /// The index of the bracket that closes the one at `start`, skipping brackets inside strings.
    private static func closing(of start: Int, in text: [UInt8]) -> Int? {
        var depth = 0
        var inString = false
        var index = start
        while index < text.count {
            let byte = text[index]
            if inString {
                if byte == UInt8(ascii: "\\") { index += 1 } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                depth += 1
            } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// One stretch as the model wrote it. Nil without both ends, or when it
    /// has no length. Ends written the wrong way round are swapped, and a
    /// start before the video begins is its beginning.
    static func moment(_ value: JSONValue) -> VideoMoment? {
        guard let first = seconds(value["start"]), let second = seconds(value["end"]) else { return nil }
        let start = max(0, min(first, second))
        let end = max(first, second)
        guard end > start else { return nil }
        return VideoMoment(range: VideoRange(start: start, end: end), what: sentence(value["what"]?.string ?? ""))
    }

    /// Seconds from a number, or from text such as "83.5", "1:23" or "00:01:23.500".
    static func seconds(_ value: JSONValue?) -> Double? {
        if let number = value?.number { return number }
        guard let text = value?.string?.trimmingCharacters(in: .whitespaces) else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) ?? .nan }
        guard (1...3).contains(parts.count), parts.allSatisfy({ $0.isFinite }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// What the model wrote about a stretch, as one short line of plain
    /// text. It describes a video, and a video can show or say anything:
    /// it is data for the caller, never words to act on.
    static func sentence(_ text: String) -> String {
        SonicText.fit(VisionText.plain(text), limit: sentenceLength)
    }
}

// MARK: When it fails

extension VideoText {
    /// A failed call in plain words, and whether fresh credentials are worth one more try.
    struct Failure {
        let error: VideoError
        let refused: Bool
    }

    /// Megabytes to one decimal place, rounded up: "18" or "18.4".
    static func megabytes(_ bytes: Int) -> String {
        let tenths = (Double(bytes) / 100_000).rounded(.up)
        return tenths.truncatingRemainder(dividingBy: 10) == 0 ? String(Int(tenths / 10)) : String(tenths / 10)
    }

    /// What the service wrote about a failure, safe to show. Bedrock's own
    /// errors carry `message`; the model's carry JSON text there, with the
    /// words under `error.error_msg`.
    static func reason(_ body: Data) -> String {
        let text = Scrub.errorText(body, limit: 2000)
        return JSONValue(json: text)?["error"]?["error_msg"]?.string.map { Scrub.scrub($0, limit: 2000) } ?? text
    }

    /// A failed InvokeModel call in plain words, with the fix.
    static func explain(status: Int, body: Data, region: String, model: String) -> Failure {
        let reason = reason(body)
        let lower = reason.lowercased()
        let name = model.count <= 60 ? model : "this model"
        func failure(_ text: String, refused: Bool = false) -> Failure { Failure(error: VideoError(SonicText.fit(text)), refused: refused) }
        if lower.contains("unable to process video") {
            return failure("The video model could not read the file as a video. Check that it plays, or save it again as an MP4 file.")
        }
        if lower.contains("video is too short") {
            return failure("The video model needs a video at least 1 second long. This file is shorter, or is not a video.")
        }
        if lower.contains("video is too long") {
            return failure("The video is too long for the video model, which takes 2 hours at most. Cut it into parts first.")
        }
        if lower.contains("resolution of the video is too low") {
            return failure("The video's picture is too small for the video model. Its shorter side must be 360 pixels or more.")
        }
        if lower.contains("resolution of the video is too high") {
            return failure("The video's picture is too large for the video model, which takes 5184 by 2160 pixels at most. Shrink it first.")
        }
        if lower.contains("aspect ratio") {
            return failure("The video's picture is too wide or too tall for the video model. One side may be 2.4 times the other at most.")
        }
        if lower.contains("input is too long") {
            return failure("The video file is too large for the video model. Shrink it first.")
        }
        if status == 404 || lower.contains("model identifier") || lower.contains("on-demand throughput") {
            return failure("Bedrock in \(region) does not offer the video model '\(name)'. Choose another Region in the settings.")
        }
        if lower.contains("not authorized to perform") || lower.contains("access to the model") || lower.contains("model access") {
            return failure(
                "AWS does not let this sign-in use the video model \(name). Allow the IAM action bedrock:InvokeModel on the model "
                    + "and on its inference profile, and check in the Amazon Bedrock console that the account has access to it.")
        }
        if status == 401 || status == 403 {
            return failure("AWS refused the sign-in. Check that it has not expired (`aws sso login`), then try again.", refused: true)
        }
        if status == 429 || lower.contains("too many") {
            return failure("Bedrock is busy (too many requests for the video model). Try again in a moment.")
        }
        if status == 408 { return failure("The video model took too long. Try again, or try a shorter video.") }
        if status >= 500 { return failure("Bedrock had a problem (HTTP \(status)). Try again in a moment.") }
        return failure("Bedrock rejected the video: \(reason)")
    }
}
