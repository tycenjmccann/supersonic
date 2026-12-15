import CoreGraphics
import Foundation
import ImageIO
import SonicKit
import SuperSonicTypes

/// `sonic-probe vision`: one question or one pointing request about a JPEG,
/// with its time. `--batch <file>` runs a list of them on one connection, as
/// the app does: a JSON array of {"image", "frame": [x, y, w, h], "point" or "ask"}.
enum VisionProbe {
    static func shot(_ path: String, frame: [Double]?) -> Screenshot? {
        guard let jpeg = FileManager.default.contents(atPath: path), let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        // Where on the screen the picture was taken, in points. Without it, points are pixels of the picture.
        var rect = CGRect(x: 0, y: 0, width: width, height: height)
        if let frame, frame.count == 4 { rect = CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]) }
        return Screenshot(jpeg: jpeg, pixelSize: CGSize(width: width, height: height), frame: rect)
    }

    static func run(_ arguments: inout Arguments) async -> Int32 {
        let model = arguments.value("model") ?? BedrockVision.defaultModel
        let vision = BedrockVision(settings: arguments.settings, model: model)
        var jobs: [(image: String, frame: [Double]?, point: String?, ask: String?)] = []
        if let batch = arguments.value("batch") {
            guard let data = FileManager.default.contents(atPath: batch), let list = try? JSONDecoder().decode([JSONValue].self, from: data) else {
                return fail("\(batch) is not a JSON list of jobs")
            }
            for job in list {
                jobs.append((job["image"]?.string ?? "", job["frame"]?.array?.compactMap(\.number), job["point"]?.string, job["ask"]?.string))
            }
        } else {
            guard let path = arguments.value("image") else { return fail("name a JPEG with --image <file>") }
            let frame = arguments.value("frame").map { $0.split(separator: ",").compactMap { Double($0) } }
            let job = (path, frame, arguments.value("point"), arguments.value("ask") ?? "What is on the screen?")
            jobs = Array(repeating: job, count: Int(arguments.number("repeat") ?? 1))
        }
        // The id this Region is called with (its inference profile for the model).
        let asking = Date()
        let resolved = await vision.resolvedModel()
        let took = Int(Date().timeIntervalSince(asking) * 1000)
        FileHandle.standardError.write(Data("\(model) in \(arguments.settings.region) is called as \(resolved) (asked the Region in \(took) ms)\n".utf8))
        var status: Int32 = 0
        for job in jobs {
            guard let shot = shot(job.image, frame: job.frame) else { return fail("\(job.image) is not a picture") }
            var line: [String: JSONValue] = ["model": .string(resolved), "image": .string(job.image)]
            let began = Date()
            do {
                if let target = job.point {
                    let (point, reply) = try await vision.locate(target, in: shot)
                    line["target"] = .string(target)
                    line["reply"] = .string(reply)
                    line["x"] = point.map { .number(Double($0.x)) } ?? .null
                    line["y"] = point.map { .number(Double($0.y)) } ?? .null
                } else {
                    line["ask"] = .string(job.ask ?? "")
                    line["answer"] = .string(try await vision.ask(job.ask ?? "What is on the screen?", about: shot))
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
