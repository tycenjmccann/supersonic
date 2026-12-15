// Eyes for a voice model that has none. Nova Sonic takes speech and text,
// never images, so a question about the screen goes to a vision model on
// Amazon Bedrock: one screenshot and one question in, a short answer out.
// Plain HTTPS to the Converse API with signed headers; no SDK.
import CoreGraphics
import Foundation
import SuperSonicTypes

public struct BedrockVision: Sight {
    /// Measured on real screenshots of Mac windows (131 targets whose place
    /// is known from the Accessibility tree, 15 Dec 2026): Claude Haiku 5.5
    /// put 97 % of its points on the target, Amazon Nova 2 Lite 89 %, Amazon
    /// Nova Pro 83 %, and it was the quickest of the three at pointing
    /// (0.8 to 1.0 s). All three answered the questions about the screen correctly.
    ///
    /// A base model id: the inference profile to call it through is worked
    /// out for the Region in use (`us.` in the United States, `eu.` in
    /// Europe, `jp.` in Tokyo for this model).
    public static let defaultModel = "anthropic.claude-haiku-5-5"

    let settings: AWSSettings
    let model: String
    let resolver: CredentialResolver
    let transport: VisionTransport
    let models: VisionModels

    /// `model` is a base model id (`amazon.nova-pro-v1:0`) or an inference
    /// profile id (`us.amazon.nova-pro-v1:0`). Either way the id that the
    /// Region of `settings` offers for that model is the one called.
    ///
    /// Making one does nothing on the network. The Region is asked what it
    /// offers at the first look (measured: about 0.8 s, once per Region for
    /// as long as the app runs); call `resolvedModel()` when the session
    /// starts to have that done before the first look.
    public init(settings: AWSSettings, model: String = BedrockVision.defaultModel) {
        self.init(settings: settings, model: model, resolver: .shared, transport: VisionHTTP.send, models: .shared)
    }

    init(
        settings: AWSSettings, model: String, resolver: CredentialResolver, transport: @escaping VisionTransport,
        models: VisionModels = VisionModels()
    ) {
        self.settings = settings
        self.model = model.isEmpty ? BedrockVision.defaultModel : model
        self.resolver = resolver
        self.transport = transport
        self.models = models
    }

    /// A short answer in plain sentences, on one line, fit to be read aloud.
    public func ask(_ question: String, about shot: Screenshot) async throws -> String {
        let system =
            "You are the eyes of a voice assistant that cannot see. You get one screenshot from the user's Mac and one "
            + "question about it. Answer in one or two short plain sentences that will be read aloud. No markdown, no "
            + "lists, no preamble. If the picture does not show the answer, say so in a few words."
        let reply = try await converse(system: system, prompt: question, jpeg: shot.jpeg, maxTokens: VisionText.answerTokens)
        return VisionText.plain(reply.text, cut: reply.cut)
    }

    /// Where the described thing is, in screen points, or nil if it is not there.
    public func point(at target: String, in shot: Screenshot) async throws -> CGPoint? {
        try await locate(target, in: shot).point
    }

    /// `point(at:in:)` together with what the model wrote, for logs and for the probe.
    public func locate(_ target: String, in shot: Screenshot) async throws -> (point: CGPoint?, reply: String) {
        var jpeg = shot.jpeg
        let space: CGSize  // the coordinates the model answers in, across the whole picture
        if VisionText.answersOnGrid(model) {
            // Amazon Nova: a 0 to 1000 grid whatever it is asked. A small picture is enlarged first.
            space = CGSize(width: 1000, height: 1000)
            if max(shot.pixelSize.width, shot.pixelSize.height) < VisionText.smallPicture {
                jpeg = VisionImage.enlarged(jpeg, by: 2) ?? jpeg
            }
        } else {
            // Claude: pixels of the picture as the model sees it, which is smaller than a large screenshot.
            let limits = VisionImage.claudeLimits(model: model)
            let seen = VisionImage.claudeSize(
                width: Int(shot.pixelSize.width), height: Int(shot.pixelSize.height), maxEdge: limits.edge, maxTokens: limits.tokens)
            space = CGSize(width: seen.width, height: seen.height)
        }
        let prompt = VisionText.pointPrompt(target, space: space, grid: VisionText.answersOnGrid(model))
        let reply = try await converse(system: nil, prompt: prompt, jpeg: jpeg, maxTokens: VisionText.pointTokens)
        return (VisionText.point(in: reply.text, shot: shot, space: space), reply.text)
    }

    // MARK: The call

    /// The model id this Region is called with: the inference profile it
    /// offers for the model. Asked of the Region once, then remembered.
    public func resolvedModel() async -> String {
        await models.id(for: model, region: settings.region) { try await listProfiles() }
    }

    func url(for id: String) -> String {
        "https://bedrock-runtime.\(settings.region).amazonaws.com/model/\(SigV4.percentEncode(id))/converse"
    }

    /// The inference profiles Amazon Bedrock defines for this Region (ListInferenceProfiles).
    func listProfiles() async throws -> [InferenceProfile] {
        var all: [InferenceProfile] = []
        var next: String?
        for _ in 0..<5 {  // a Region has about a hundred; one page holds a thousand
            var address = "https://bedrock.\(settings.region).amazonaws.com/inference-profiles?maxResults=1000&type=SYSTEM_DEFINED"
            if let next { address += "&nextToken=" + SigV4.percentEncode(next) }
            guard let target = URL(string: address) else { throw AWSError("the Region name does not make a web address") }
            let credentials = try await resolver.credentials(for: settings)
            var request = URLRequest(url: target, timeoutInterval: 10)
            request.httpMethod = "GET"
            let signed = SigV4.signHeaders(
                method: "GET", url: address, body: Data(), credentials: credentials, region: settings.region, service: SonicWire.service)
            for (name, value) in signed { request.setValue(value, forHTTPHeaderField: name) }
            let (data, status) = try await transport(request)
            guard status == 200 else { throw AWSError("Bedrock would not list its inference profiles (HTTP \(status))") }
            let page = try VisionModels.profiles(in: data)
            all += page.profiles
            next = page.next
            if next == nil { break }
        }
        return all
    }

    func body(system: String?, prompt: String, jpeg: Data, maxTokens: Int) -> Data {
        let image: JSONValue = ["image": ["format": "jpeg", "source": ["bytes": .string(jpeg.base64EncodedString())]]]
        // Always capped: left unset, the model's own maximum is reserved against the quota.
        var inference: [String: JSONValue] = ["maxTokens": .number(Double(maxTokens))]
        var request: [String: JSONValue] = ["messages": [["role": "user", "content": [image, ["text": .string(prompt)]]]]]
        if model.lowercased().contains("anthropic") {
            // Current Claude models think before they answer unless told not
            // to, and the thinking counts against the cap: a short answer
            // comes back empty. They also refuse a request that sets `temperature`.
            request["additionalModelRequestFields"] = ["thinking": ["type": "disabled"]]
        } else {
            inference["temperature"] = 0  // the same answer every time
        }
        request["inferenceConfig"] = .object(inference)
        if let system { request["system"] = [["text": .string(system)]] }
        return Data(JSONValue.object(request).json.utf8)
    }

    func converse(system: String?, prompt: String, jpeg: Data, maxTokens: Int) async throws -> (text: String, cut: Bool) {
        let body = body(system: system, prompt: prompt, jpeg: jpeg, maxTokens: maxTokens)
        var last = SonicError(.retry, "Bedrock did not answer. Try again in a moment.")
        for attempt in 0..<2 {  // once more with fresh credentials if the cached ones were refused
            let credentials: AWSCredentials
            do { credentials = try await resolver.credentials(for: settings) } catch { throw SonicError(.fatal, "\(error)") }
            let url = url(for: await resolvedModel())
            guard let target = URL(string: url) else {
                throw SonicError(.fatal, "The Region name \(settings.region) does not make a web address. Choose another in the settings.")
            }
            var request = URLRequest(url: target, timeoutInterval: 30)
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
                let host = "bedrock-runtime.\(settings.region).amazonaws.com"
                let timedOut = (error as? URLError)?.code == .timedOut
                throw SonicError(.retry, "\(timedOut ? "Timed out reaching" : "Cannot reach") \(host). Check the network connection, then try again.")
            }
            if status == 200 { return try VisionText.reply(data) }
            last = VisionText.explain(status: status, body: data, region: settings.region, model: model)
            guard last.action == .auth, attempt == 0 else { break }
            resolver.forget()
        }
        throw last
    }
}

/// One HTTPS request: the body and the status that came back.
typealias VisionTransport = @Sendable (URLRequest) async throws -> (Data, Int)

enum VisionHTTP {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)  // kept, so the next question reuses the connection
    }()

    static let send: VisionTransport = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
