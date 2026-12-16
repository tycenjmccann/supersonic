// The hand that decides what to draw. A Claude model on Amazon Bedrock is
// asked for a simple line drawing as SVG paths in a small box; the paths are
// turned into points and fitted inside the canvas. One plain HTTPS call to
// the Converse API with signed headers, as the vision call makes; no SDK.
//
// SVG and not lists of points, by looking at both: asked for points, the
// models gave polygons for round things and Claude Haiku 5.5 twice sent JSON
// that could not be read; asked for SVG, every reply could be read and
// curves came as curves.
import CoreGraphics
import Foundation
import SuperSonicTypes

public struct BedrockArtist: StrokeArtist {
    /// Chosen by looking at what each model drew, asked twice for a cat, a
    /// house, a bicycle and a cat wearing a hat (us-east-1, 15 Dec 2026).
    /// Claude Opus 5.5 took 2.8 to 5.4 s (4.2 s in the middle) and all eight
    /// pictures were plainly the thing asked for, as were eight harder ones
    /// (an elephant, a dog on a skateboard). Claude Sonnet 5.5 took 2.3 to
    /// 3.9 s; its pictures were cruder but could be recognised, and two of
    /// the harder ones could not: it is the one to choose when a second
    /// matters more than the picture. Claude Haiku 5.5 took 1.2 to 2.5 s and
    /// half of its pictures could not be recognised.
    ///
    /// A base model id: the inference profile to call it through is worked
    /// out for the Region in use, as for the vision call.
    public static let defaultModel = "anthropic.claude-opus-5-5"

    /// Room for a detailed drawing. A reply cut at the cap keeps its whole strokes.
    static let replyTokens = 2000
    /// The user is waiting on a voice call: a drawing that takes longer than this is given up.
    static let timeout: TimeInterval = 30
    /// The most characters of the subject that are sent.
    static let mostSubject = 200

    let settings: AWSSettings
    let model: String
    let resolver: CredentialResolver
    let transport: VisionTransport
    let models: VisionModels

    /// `model` is a base model id (`anthropic.claude-opus-5-5`) or an
    /// inference profile id (`us.anthropic.claude-opus-5-5`). Making one does
    /// nothing on the network; `resolvedModel()` asks the Region what it
    /// offers ahead of the first drawing.
    public init(settings: AWSSettings, model: String = BedrockArtist.defaultModel) {
        self.init(settings: settings, model: model, resolver: .shared, transport: VisionHTTP.send, models: .shared)
    }

    init(
        settings: AWSSettings, model: String, resolver: CredentialResolver, transport: @escaping VisionTransport,
        models: VisionModels = VisionModels()
    ) {
        self.settings = settings
        self.model = model.isEmpty ? BedrockArtist.defaultModel : model
        self.resolver = resolver
        self.transport = transport
        self.models = models
    }

    /// The strokes of a simple line drawing of `subject`, every point inside
    /// `canvas`, in the order the model listed them: big shapes first.
    public func strokes(for subject: String, in canvas: CGRect) async throws -> [[CGPoint]] {
        let subject = Self.clean(subject)
        guard !subject.isEmpty else { throw DrawError.noSubject }
        try Sketch.check(canvas)  // before the model is asked for anything
        let box = Sketch.box(for: canvas.size)
        let reply = try await converse(prompt: Self.prompt(subject, box: box))
        return try Sketch.fit(try Sketch.strokes(in: reply, box: box), into: canvas)
    }

    // MARK: The words

    static let system = "You make simple line drawings that a pen will trace. You answer with the drawing and nothing else."

    /// The request for one drawing. Changed only with a look at what the models draw from it.
    static func prompt(_ subject: String, box: CGSize) -> String {
        let (width, height) = (Int(box.width), Int(box.height))
        return """
            Draw this as a simple line drawing: \(subject)

            Answer with one SVG and nothing else: no words, no code fence. Use exactly this form:
            <svg viewBox="0 0 \(width) \(height)"><path d="..."/><path d="..."/></svg>

            Rules:
            - Only <path> elements with a d attribute. No other shapes, no groups, no transform, no style, no text.
            - A pen traces each path as one stroke: outlines only, no fill, no shading. Every line shows, so leave out whatever is hidden behind something else.
            - It must be recognised at a glance: clear proportions and the few features that make it what it is.
            - Parts that touch in life touch in the drawing: give lines that join the same end point, and set one thing on another with no gap and no overlap.
            - Between 8 and 24 paths, in the order a person would draw them: the big shapes first, then the details.
            - Fill most of the \(width) by \(height) box and keep every point inside it. Whole numbers only.
            """
    }

    /// The subject on one line and no longer than `mostSubject`.
    static func clean(_ subject: String) -> String {
        let flat = subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(flat.prefix(mostSubject)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: The call

    /// The model id this Region is called with: the inference profile it
    /// offers for the model. Asked of the Region once (about 0.8 s), then
    /// remembered; call it when the session starts and the first drawing does not wait for it.
    public func resolvedModel() async -> String {
        let lookup = BedrockVision(settings: settings, model: model, resolver: resolver, transport: transport, models: models)
        let id = await lookup.resolvedModel()
        // No profile was found (the list could not be read): the three Claude
        // models are reached through the geography each Region was seen to use.
        if id == model, let geography = Self.seen[settings.region], Self.measured.contains(model) { return geography + model }
        return id
    }

    /// The models this was measured with, and the geography of their inference
    /// profiles in the four Regions with Nova Sonic, as offered on 15 Dec 2026.
    static let measured = ["anthropic.claude-haiku-5-5", "anthropic.claude-sonnet-5-5", "anthropic.claude-opus-5-5"]
    static let seen = ["us-east-1": "us.", "us-west-2": "us.", "eu-north-1": "eu.", "ap-northeast-1": "jp."]

    func url(for id: String) -> String {
        "https://bedrock-runtime.\(settings.region).amazonaws.com/model/\(SigV4.percentEncode(id))/converse"
    }

    /// What keeps a Claude model from thinking before it draws: the thinking
    /// adds seconds and counts against the cap. Each model takes a different
    /// switch and refuses the others' (HTTP 400, seen live). None takes `temperature`.
    static func modelFields(_ model: String) -> JSONValue? {
        let name = model.lowercased()
        guard name.contains("anthropic") else { return nil }
        // Claude Opus 5.5 cannot have its thinking switched off; it is told to spend little on it.
        if name.contains("opus-5-5") { return ["output_config": ["effort": "low"]] }
        if name.contains("sonnet-5-5") { return ["thinking": ["type": "between_tools"]] }
        return ["thinking": ["type": "disabled"]]
    }

    func body(prompt: String) -> Data {
        var request: [String: JSONValue] = [
            "system": [["text": .string(Self.system)]],
            "messages": [["role": "user", "content": [["text": .string(prompt)]]]],
            // Always capped: left unset, the model's own maximum is reserved against the quota.
            "inferenceConfig": ["maxTokens": .number(Double(Self.replyTokens))],
        ]
        if let fields = Self.modelFields(model) { request["additionalModelRequestFields"] = fields }
        return Data(JSONValue.object(request).json.utf8)
    }

    /// The text of the model's reply.
    func converse(prompt: String) async throws -> String {
        let body = body(prompt: prompt)
        let host = "bedrock-runtime.\(settings.region).amazonaws.com"
        var last = DrawError("Bedrock did not answer. Try again in a moment.")
        for attempt in 0..<2 {  // once more with fresh credentials if the cached ones were refused
            let credentials: AWSCredentials
            do { credentials = try await resolver.credentials(for: settings) } catch { throw DrawError("\(error)") }
            let url = url(for: await resolvedModel())
            guard let target = URL(string: url) else {
                throw DrawError("The Region name \(settings.region) does not make a web address. Choose another in the settings.")
            }
            var request = URLRequest(url: target, timeoutInterval: Self.timeout)
            request.httpMethod = "POST"
            request.httpBody = body
            let signed = SigV4.signHeaders(
                method: "POST", url: url, headers: ["content-type": "application/json"], body: body, credentials: credentials,
                region: settings.region, service: SonicWire.service)
            for (name, value) in signed { request.setValue(value, forHTTPHeaderField: name) }
            let (data, status): (Data, Int)
            do {
                (data, status) = try await transport(request)
            } catch {
                // Stopped by the user (Esc twice): that is not a network fault.
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                if (error as? URLError)?.code == .timedOut {
                    throw DrawError("The drawing took too long to come back from \(host). Try again, or ask for something simpler.")
                }
                throw DrawError("Cannot reach \(host). Check the network connection, then try again.")
            }
            if status == 200 {
                guard let reply = try? VisionText.reply(data) else { throw DrawError.unreadable }
                return reply.text
            }
            let explained = Self.explain(status: status, body: data, region: settings.region, model: model)
            last = explained.error
            guard explained.signIn, attempt == 0 else { break }
            resolver.forget()
        }
        throw last
    }

    /// A failed call in plain words, with the fix. `signIn` is true when fresh credentials may help.
    static func explain(status: Int, body: Data, region: String, model: String) -> (error: DrawError, signIn: Bool) {
        let message = Scrub.errorText(body, limit: 160)
        let lower = message.lowercased()
        let name = model.count <= 60 ? model : "this model"
        if status == 404 || lower.contains("model identifier") || lower.contains("on-demand throughput") {
            return (DrawError("Bedrock in \(region) does not offer the drawing model '\(name)'. Choose another model or Region in the settings."), false)
        }
        if lower.contains("access to the model") || lower.contains("model access") {
            return (
                DrawError(
                    "This AWS account cannot use \(name) yet. Open the Amazon Bedrock console, find it in the model catalog "
                        + "and request access, then try again."), false
            )
        }
        if status == 401 || status == 403 {
            return (
                DrawError(
                    "AWS refused the drawing. Check that the AWS sign-in has not expired (`aws sso login`) and that the "
                        + "identity is allowed the IAM action bedrock:InvokeModel on \(name)."), true
            )
        }
        if status == 429 || lower.contains("too many") {
            return (DrawError("Bedrock is busy (too many requests for \(name)). Try again in a moment."), false)
        }
        if status >= 500 { return (DrawError("Bedrock had a problem (HTTP \(status)). Try again in a moment."), false) }
        return (DrawError("Bedrock rejected the drawing: \(message)"), false)
    }
}
