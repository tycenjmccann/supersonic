import Foundation
import SonicKit
import SuperSonicTypes

/// `sonic-probe video`: one request about a video file against the video
/// model on Amazon Bedrock, with its time. It plays nothing.
///
///   sonic-probe video --file <movie> --ask "<request>" [--count <n>] [--once] [--repeat <n>]
///                     [--model <id>] [--region <name>] [--profile <name>]
///   sonic-probe video --file <movie> --body <request.json> [--limit <bytes>]
///
/// `--once` sends the request once instead of twice. `--body` sends a request
/// as written in the file (every field but the video, as on the model's page
/// on AWS) and prints the reply as it came: for measuring request shapes.
/// `--limit` raises the largest file sent, to find where the service stops.
enum VideoProbe {
    static func run(_ arguments: inout Arguments) async -> Int32 {
        guard let path = arguments.value("file") else { return fail("name a video with --file <movie>") }
        let file = URL(fileURLWithPath: path)
        let model = arguments.value("model") ?? BedrockVideo.defaultModel
        var video = BedrockVideo(settings: arguments.settings, model: model)
        if arguments.flag("once") { video.asksTwice = false }
        if let limit = arguments.number("limit") { video.byteLimit = Int(limit) }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let asking = Date()
        let resolved = await video.resolvedModel()
        let took = Int(Date().timeIntervalSince(asking) * 1000)
        FileHandle.standardError.write(Data("\(model) in \(arguments.settings.region) is called as \(resolved) (asked the Region in \(took) ms)\n".utf8))
        var status: Int32 = 0
        for _ in 0..<Int(arguments.number("repeat") ?? 1) {
            var line: [String: JSONValue] = ["model": .string(resolved), "file": .string(file.lastPathComponent), "bytes": .number(Double(bytes))]
            let began = Date()
            do {
                if let body = arguments.value("body") {
                    guard let text = FileManager.default.contents(atPath: body), let fields = JSONValue(json: String(decoding: text, as: UTF8.self)) else {
                        return fail("\(body) is not a JSON object")
                    }
                    let reply = String(decoding: try await video.send(fields, with: file), as: UTF8.self)
                    line["reply"] = JSONValue(json: reply) ?? .string(reply)
                } else {
                    let ask = arguments.value("ask") ?? "The most interesting moment."
                    let moments = try await video.find(ask, in: file, atMost: Int(arguments.number("count") ?? 3))
                    line["ask"] = .string(ask)
                    line["moments"] = .array(moments.map { ["start": .number($0.range.start), "end": .number($0.range.end), "what": .string($0.what)] })
                }
            } catch {
                line["error"] = .string("\(error)")
                status = 1
            }
            line["ms"] = .number((Date().timeIntervalSince(began) * 1000).rounded())
            print(JSONValue.object(line).json)
        }
        return status
    }
}
