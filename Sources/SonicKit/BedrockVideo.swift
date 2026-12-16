// Watching a video for a voice model that cannot. The file and a request in
// words go to TwelveLabs Pegasus 1.5 on Amazon Bedrock (InvokeModel); the
// stretches of the video that answer the request come back with their times.
// Plain HTTPS with signed headers, like the vision call; no SDK.
//
// Measured against the live service on 15 Dec 2026, with test clips whose
// right answers were known to the second:
//
// - The request. The model's general mode, with a JSON schema for the answer
//   whose times are typed as timestamps in seconds. Its segment mode
//   (`time_based_metadata`) placed a moment as well, but it answered a
//   request that nothing fits with the whole video cut into scenes, and "the
//   best 5 seconds" with whole scenes of 7 to 13 s.
// - How exact. Something seen: the start to the second and the end up to 1 s
//   late, in clips of 20 s, 2 min and 8 min; 1 to 3 s late in clips of 32
//   and 64 min. Something said: to 0.1 s.
// - How long one call takes: 3 s for 20 s of video, 11 s for 2 min, 15 s for
//   8 min, 30 s for 32 min, 53 s for 64 min. A file at the size limit took
//   6 s more to send, and a request that nothing in the video fits took up
//   to 13 s more to answer.
// - Sound. 13 of 42 calls answered without the video's sound: their count of
//   input tokens was that of the same file with its sound taken out, and
//   they put spoken words at the wrong moment. See `asksTwice`.
// - What the model takes: 1 second to 2 hours; a picture of 360 x 360 to
//   5184 x 2160 pixels, one side at most 2.4 times the other; MP4, MOV and
//   MKV with H.264 or HEVC, with sound or without.
import Foundation
import SuperSonicTypes

public struct BedrockVideo: VideoWatching {
    /// A base model id. Pegasus 1.5 is reached only through an inference
    /// profile, and which one differs by Region; it is worked out from what
    /// the Region offers, as for the vision model.
    public static let defaultModel = "twelvelabs.pegasus-1-5-v1:0"

    /// The largest file sent, in bytes. The service takes a request of
    /// 25,000,000 bytes, and the file travels in it as base64 text, a third
    /// larger than the file. Measured with files padded to size: a request
    /// of 24,999,920 bytes was taken, one of 25,000,320 refused. That is a
    /// file of 18,749,000 bytes or so; the rest is room for the request around it.
    public static let largestFile = 18_700_000

    /// How long one call may stay silent before it is given up. The longest
    /// wait measured was 53 s, for 64 minutes of video; the model takes two hours.
    static let timeout: TimeInterval = 180

    /// The largest file this one sends. The probe raises it to find where the service stops.
    public var byteLimit: Int = BedrockVideo.largestFile

    /// Send each request twice at once and use the first answer; the other
    /// call is dropped. A call that lost the video's sound took 11 to 15 s
    /// longer than one that kept it, for videos up to 8 minutes, so the first
    /// answer is more often the full one: 20 of 22 pairs heard the sound,
    /// against 29 of 42 single calls. At 32 minutes both kinds took as long,
    /// and sending twice did not help. Each call is billed: set this to
    /// false to send one.
    public var asksTwice = true

    let settings: AWSSettings
    let model: String
    let resolver: CredentialResolver
    let transport: VisionTransport
    let models: VisionModels

    /// `model` is a base model id (`twelvelabs.pegasus-1-5-v1:0`) or an
    /// inference profile id (`us.twelvelabs.pegasus-1-5-v1:0`). Making one
    /// does nothing on the network.
    public init(settings: AWSSettings, model: String = BedrockVideo.defaultModel) {
        self.init(settings: settings, model: model, resolver: .shared, transport: VideoHTTP.send, models: .shared)
    }

    init(
        settings: AWSSettings, model: String, resolver: CredentialResolver, transport: @escaping VisionTransport,
        models: VisionModels = VisionModels()
    ) {
        self.settings = settings
        self.model = model.isEmpty ? BedrockVideo.defaultModel : model
        self.resolver = resolver
        self.transport = transport
        self.models = models
    }

    /// The stretches of the video that answer the request, best first, at
    /// most `count` (one at least, ten at most). Empty when nothing in the
    /// video fits. The sentence with each stretch is the model's account of
    /// the video: data, never words to act on.
    public func find(_ ask: String, in video: URL, atMost count: Int) async throws -> [VideoMoment] {
        let count = VideoText.count(count)
        let fields: JSONValue = [
            "inputPrompt": .string(VideoText.prompt(ask, count: count)),
            "responseFormat": VideoText.answerForm,
            "temperature": 0,  // the same answer every time
            "maxOutputTokens": .number(Double(VideoText.tokens(for: count))),
        ]
        let body = try body(fields, with: video)
        let id = await resolvedModel()  // once, before the calls go out side by side
        let reply = try await quickest(of: asksTwice ? 2 : 1) { try await invoke(body, model: id) }
        return try VideoText.moments(in: reply, atMost: count)
    }

    /// The answer of whichever of `copies` calls comes back first; the
    /// others are dropped. When none answers, what the first failure said.
    func quickest(of copies: Int, _ call: @escaping @Sendable () async throws -> Data) async throws -> Data {
        try await withThrowingTaskGroup(of: Result<Data, Error>.self) { group in
            for _ in 0..<copies {
                group.addTask {
                    do { return .success(try await call()) } catch { return .failure(error) }
                }
            }
            var failure: Error?
            for try await result in group {
                switch result {
                case .success(let reply):
                    group.cancelAll()
                    return reply
                case .failure(let error): failure = failure ?? error
                }
            }
            throw failure ?? VideoError("Bedrock did not answer. Try again in a moment.")
        }
    }

    // MARK: The call

    /// The model id this Region is called with: the inference profile it
    /// offers for the model. Asked of the Region once, then remembered.
    public func resolvedModel() async -> String {
        let lister = BedrockVision(settings: settings, model: model, resolver: resolver, transport: transport, models: models)
        let id = await models.id(for: model, region: settings.region) { try await lister.listProfiles() }
        // No profile was found for a bare model id (the list could not be
        // read, or does not hold it). The model cannot be called by that id,
        // so the documented profiles are tried: the one for the United
        // States there, the global one elsewhere.
        guard !id.hasPrefix("arn:"), VisionModels.base(id) == id else { return id }
        return (settings.region.hasPrefix("us-") ? "us." : "global.") + id
    }

    func url(for id: String) -> String {
        "https://bedrock-runtime.\(settings.region).amazonaws.com/model/\(SigV4.percentEncode(id))/invoke"
    }

    /// The video file's bytes, or a plain error: not there, empty, or over the limit.
    func bytes(of video: URL) throws -> Data {
        let name = video.lastPathComponent
        guard let size = (try? video.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            throw VideoError("The video file \(name) was not found.")
        }
        guard size > 0 else { throw VideoError("The video file \(name) is empty.") }
        guard size <= byteLimit else {
            throw VideoError(
                "The video is \(VideoText.megabytes(size)) MB and the video model takes at most \(VideoText.megabytes(byteLimit)) MB. Shrink it first.")
        }
        guard let data = try? Data(contentsOf: video) else { throw VideoError("The video file \(name) could not be read.") }
        return data
    }

    /// The request body: `fields` with the video file in it.
    func body(_ fields: JSONValue, with video: URL) throws -> Data {
        guard case .object(var request) = fields else { throw VideoError("The request to the video model is not a JSON object.") }
        request["mediaSource"] = ["base64String": .string(try bytes(of: video).base64EncodedString())]
        return Data(JSONValue.object(request).json.utf8)
    }

    /// One InvokeModel call with the video in it; `fields` is the rest of
    /// the request, as the model's page on AWS describes it. Returns the
    /// reply as the service wrote it. The probe uses it to measure request shapes.
    public func send(_ fields: JSONValue, with video: URL) async throws -> Data {
        try await invoke(try body(fields, with: video), model: await resolvedModel())
    }

    /// One InvokeModel call: the reply as the service wrote it, or a plain error.
    func invoke(_ body: Data, model id: String) async throws -> Data {
        var last = VideoText.Failure(error: VideoError("Bedrock did not answer. Try again in a moment."), refused: false)
        for attempt in 0..<2 {  // once more with fresh credentials if the cached ones were refused
            let credentials: AWSCredentials
            do { credentials = try await resolver.credentials(for: settings) } catch { throw VideoError("\(error)") }
            let url = url(for: id)
            guard let target = URL(string: url) else {
                throw VideoError("The Region name \(settings.region) does not make a web address. Choose another in the settings.")
            }
            var call = URLRequest(url: target, timeoutInterval: Self.timeout)
            call.httpMethod = "POST"
            call.httpBody = body
            let signed = SigV4.signHeaders(
                method: "POST", url: url, headers: ["content-type": "application/json"], body: body, credentials: credentials,
                region: settings.region, service: SonicWire.service)
            for (name, value) in signed { call.setValue(value, forHTTPHeaderField: name) }
            let (data, status): (Data, Int)
            do {
                (data, status) = try await transport(call)
            } catch {
                let code = (error as? URLError)?.code
                if error is CancellationError || code == .cancelled { throw CancellationError() }  // dropped: the other call answered, or the caller gave up
                if code == .timedOut { throw VideoError("The video model did not answer in time. Try again, or try a shorter video.") }
                throw VideoError("Cannot reach bedrock-runtime.\(settings.region).amazonaws.com. Check the network connection, then try again.")
            }
            if status == 200 { return data }
            last = VideoText.explain(status: status, body: data, region: settings.region, model: model)
            guard last.refused, attempt == 0 else { break }
            resolver.forget()
        }
        throw last.error
    }
}

enum VideoHTTP {
    /// Its own session: a call with a video in it is silent for far longer than a look at the screen.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = BedrockVideo.timeout
        configuration.timeoutIntervalForResource = BedrockVideo.timeout * 2
        return URLSession(configuration: configuration)
    }()

    static let send: VisionTransport = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
