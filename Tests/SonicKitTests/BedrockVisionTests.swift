// The vision call against a stub transport: what is sent to Bedrock for each
// model family, how a reply becomes a screen point or one plain line, and
// what the user is told when the call fails. No network.
import CoreGraphics
import Foundation
import ImageIO
import SuperSonicTypes
import Testing
import UniformTypeIdentifiers

@testable import SonicKit

/// A real JPEG of a given size, made here.
func testJPEG(width: Int, height: Int) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return out as Data
}

func pixelSize(of jpeg: Data) -> CGSize? {
    guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    return CGSize(width: image.width, height: image.height)
}

/// Bedrock, as far as `BedrockVision` can tell: records each request and
/// answers from a script. Requests for the Region's list of inference
/// profiles are kept apart (`listings`) and answered from `offered`.
final class StubBedrock: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)]
    private var seen: [URLRequest] = []
    private var listed: [URLRequest] = []
    var failure: Error?
    /// The inference profiles of the Region: id, and the Regions each model in it runs in.
    var offered: [(id: String, regions: [String])] = [
        ("us.anthropic.claude-haiku-5-5", ["us-east-1", "us-east-2", "us-west-2"]), ("global.anthropic.claude-haiku-5-5", ["us-east-1"]),
        ("us.amazon.nova-pro-v1:0", ["us-east-1", "us-east-2", "us-west-2"]),
        ("us.amazon.nova-2-lite-v1:0", ["us-east-1", "us-east-2", "us-west-2"]), ("global.amazon.nova-2-lite-v1:0", ["us-east-1"]),
    ]
    /// The status the list is answered with (403: this identity may not list).
    var listStatus = 200
    /// Split the list over pages of this many, to exercise `nextToken`.
    var pageSize = 1000

    init(_ answers: [(Int, String)]) { self.answers = answers }

    /// A Converse reply that says `text`.
    static func says(_ text: String, stop: String = "end_turn") -> (Int, String) {
        let reply: JSONValue = ["output": ["message": ["role": "assistant", "content": [["text": .string(text)]]]], "stopReason": .string(stop)]
        return (200, reply.json)
    }

    /// The Converse requests.
    var requests: [URLRequest] { lock.withLock { seen } }
    /// The requests for the list of inference profiles.
    var listings: [URLRequest] { lock.withLock { listed } }

    /// The JSON body of request `index`.
    func body(_ index: Int = 0) -> JSONValue {
        guard requests.indices.contains(index) else { return .null }
        return JSONValue(json: String(decoding: requests[index].httpBody ?? Data(), as: UTF8.self)) ?? .null
    }

    func image(_ index: Int = 0) -> Data? {
        body(index)["messages"]?.array?.first?["content"]?.array?.first?["image"]?["source"]?["bytes"]?.string.flatMap { Data(base64Encoded: $0) }
    }

    func prompt(_ index: Int = 0) -> String {
        body(index)["messages"]?.array?.first?["content"]?.array?.last?["text"]?.string ?? ""
    }

    /// The model id in the path of Converse request `index`.
    func called(_ index: Int = 0) -> String {
        guard requests.indices.contains(index) else { return "" }
        let parts = requests[index].url?.absoluteString.components(separatedBy: "/model/").last?.components(separatedBy: "/converse").first
        return parts?.removingPercentEncoding ?? ""
    }

    private func list(_ request: URLRequest) -> (Data, Int) {
        guard listStatus == 200 else { return (Data(#"{"message": "not authorized to perform: bedrock:ListInferenceProfiles"}"#.utf8), listStatus) }
        let query = request.url?.query ?? ""
        let start = query.components(separatedBy: "nextToken=").dropFirst().first.flatMap { Int($0.components(separatedBy: "&")[0]) } ?? 0
        let page = offered.dropFirst(start).prefix(pageSize)
        let summaries = page.map { profile -> JSONValue in
            let base = VisionModels.base(profile.id)
            let models = profile.regions.map { JSONValue.object(["modelArn": .string("arn:aws:bedrock:\($0)::foundation-model/\(base)")]) }
            return ["inferenceProfileId": .string(profile.id), "status": "ACTIVE", "type": "SYSTEM_DEFINED", "models": .array(models)]
        }
        var reply: [String: JSONValue] = ["inferenceProfileSummaries": .array(Array(summaries))]
        if start + pageSize < offered.count { reply["nextToken"] = .string("\(start + pageSize)") }
        return (Data(JSONValue.object(reply).json.utf8), 200)
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if request.url?.host?.hasPrefix("bedrock.") == true {
            lock.withLock { listed.append(request) }
            if let failure { throw failure }
            return list(request)
        }
        let answer = lock.withLock { () -> (Int, String) in
            seen.append(request)
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
        if let failure { throw failure }
        return (Data(answer.1.utf8), answer.0)
    }
}

struct VisionRig {
    let aws = FakeAWS()
    let bedrock: StubBedrock

    init(_ answers: (Int, String)...) {
        bedrock = StubBedrock(answers)
        aws.set("AWS_ACCESS_KEY_ID", exampleKey)
        aws.set("AWS_SECRET_ACCESS_KEY", exampleSecret)
    }

    /// What this run has learned about the Regions (each rig starts knowing nothing).
    let models = VisionModels()

    func vision(_ model: String, region: String = "us-east-1") -> BedrockVision {
        let bedrock = bedrock
        return BedrockVision(
            settings: AWSSettings(region: region), model: model, resolver: aws.resolver(), transport: { try await bedrock.send($0) },
            models: models)
    }
}

let claude = "us.anthropic.claude-haiku-5-5"
let novaPro = "us.amazon.nova-pro-v1:0"

/// A window 600 x 400 points at (100, 50) on the screen, captured at 2x.
func windowShot(width: Int = 1200, height: Int = 800) -> Screenshot {
    Screenshot(jpeg: testJPEG(width: width, height: height), pixelSize: CGSize(width: width, height: height), frame: CGRect(x: 100, y: 50, width: 600, height: 400))
}

@Suite(.timeLimit(.minutes(1))) struct BedrockVisionTests {
    @Test func askSendsOneSignedConverseRequestAndReturnsOnePlainLine() async throws {
        let rig = VisionRig(StubBedrock.says("**The calculator** shows `13`.\n\n- Above it is 8+5.\n"))
        let shot = windowShot()
        let answer = try await rig.vision(novaPro).ask("What number does the calculator show?", about: shot)
        #expect(answer == "The calculator shows 13. Above it is 8+5.")  // markdown stripped, one line

        let request = try #require(rig.bedrock.requests.first)
        // The colon of the model id is escaped in the path (and signed encoded once more).
        #expect(request.url?.absoluteString == "https://bedrock-runtime.us-east-1.amazonaws.com/model/us.amazon.nova-pro-v1%3A0/converse")
        #expect(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "content-type") == "application/json")
        let authorization = try #require(request.value(forHTTPHeaderField: "authorization"))
        #expect(authorization.hasPrefix("AWS4-HMAC-SHA256 Credential=\(exampleKey)/") && authorization.contains("/us-east-1/bedrock/aws4_request"))
        #expect(authorization.contains("SignedHeaders=content-type;host;x-amz-date") && request.value(forHTTPHeaderField: "x-amz-date") != nil)
        // The signature is the one AWS will compute for these very bytes.
        let again = SigV4.signHeaders(
            method: "POST", url: request.url!.absoluteString, headers: ["content-type": "application/json"], body: request.httpBody!,
            credentials: exampleCredentials, region: "us-east-1", service: "bedrock",
            now: Date(timeIntervalSince1970: try #require(amzTime(request.value(forHTTPHeaderField: "x-amz-date")))))
        #expect(again["authorization"] == authorization)

        let body = rig.bedrock.body()
        #expect(rig.bedrock.image() == shot.jpeg)  // the screenshot as it is
        #expect(body["messages"]?.array?.first?["content"]?.array?.first?["image"]?["format"] == "jpeg")
        #expect(rig.bedrock.prompt() == "What number does the calculator show?")
        #expect(body["system"]?.array?.first?["text"]?.string?.contains("read aloud") == true)
        // Always capped, at about two sentences.
        #expect(body["inferenceConfig"] == ["maxTokens": 160, "temperature": 0])
        #expect(body["additionalModelRequestFields"] == nil)
    }

    @Test func claudeIsAskedNotToThinkAndIsNotSentATemperature() async throws {
        // Current Claude models refuse `temperature`, and think by default:
        // the thinking would use up the cap and the answer come back empty.
        let rig = VisionRig(StubBedrock.says("It shows 13."))
        _ = try await rig.vision(claude).ask("What does it show?", about: windowShot())
        let body = rig.bedrock.body()
        #expect(body["inferenceConfig"] == ["maxTokens": 160])
        #expect(body["additionalModelRequestFields"] == ["thinking": ["type": "disabled"]])
        #expect(rig.bedrock.requests.first?.url?.absoluteString.hasSuffix("/model/us.anthropic.claude-haiku-5-5/converse") == true)
    }

    @Test func anAnswerCutAtTheCapEndsAtItsLastWholeSentence() async throws {
        let rig = VisionRig(
            StubBedrock.says("The page lists three flights. The cheapest leaves at nine. The others are both in the", stop: "max_tokens"),
            StubBedrock.says("A very long single sentence that never", stop: "max_tokens"))
        let vision = rig.vision(novaPro)
        #expect(try await vision.ask("What is on the page?", about: windowShot()) == "The page lists three flights. The cheapest leaves at nine.")
        #expect(try await vision.ask("And?", about: windowShot()) == "A very long single sentence that never…")
        #expect(VisionText.plain("See [the docs](https://example.com) for _more_.\n\n1. First\n2) Second\n# Title") == "See the docs for more. First Second Title")
        #expect(VisionText.plain("2 * 3 = 6 and snake_case_name stay") == "2 * 3 = 6 and snake_case_name stay")  // not every star is markdown
    }

    @Test func claudePointsInPixelsOfThePictureItSees() async throws {
        // A picture within the model's limits is not resized: pixels of the image, straight to screen points.
        let rig = VisionRig(StubBedrock.says("[300, 200]"))
        let point = try await rig.vision(claude).point(at: "the Send button", in: windowShot())
        #expect(point == CGPoint(x: 100 + 300.0 / 1200 * 600, y: 50 + 200.0 / 800 * 400))
        #expect(rig.bedrock.prompt().contains("the Send button") && rig.bedrock.prompt().contains("1200 pixels wide and 800 pixels high"))
        #expect(rig.bedrock.body()["system"] == nil && rig.bedrock.body()["inferenceConfig"]?["maxTokens"] == 120)
        #expect(rig.bedrock.image().flatMap(pixelSize) == CGSize(width: 1200, height: 800))  // sent as it is

        // A full Retina display is over the limits: the model sees it at
        // 2383 x 1540 and answers in those pixels. Measured live: asked for
        // the 7 key of a calculator whose centre was at (699, 311) points,
        // Claude Haiku 5.5 answered [1113, 495].
        let display = Screenshot(jpeg: testJPEG(width: 2992, height: 1934), pixelSize: CGSize(width: 2992, height: 1934), frame: CGRect(x: 0, y: 0, width: 1496, height: 967))
        let large = VisionRig(StubBedrock.says("The calculator's 7 button is centered around x≈1113, y≈495.\n\n[1113, 495]"))
        let found = try #require(try await large.vision(claude).point(at: "the 7 button", in: display))
        #expect(abs(found.x - 699) < 1 && abs(found.y - 311) < 1)
        #expect(large.bedrock.prompt().contains("2383 pixels wide and 1540 pixels high"))  // told the size it sees
    }

    @Test func novaPointsOnAGridOfAThousandAndSmallPicturesAreEnlargedForIt() async throws {
        let rig = VisionRig(StubBedrock.says("[250, 500]"))
        let shot = windowShot()
        let point = try await rig.vision(novaPro).point(at: "the Send button", in: shot)
        #expect(point == CGPoint(x: 100 + 0.25 * 600, y: 50 + 0.5 * 400))
        #expect(rig.bedrock.prompt().contains("Reply with only its center point as [x, y]") && !rig.bedrock.prompt().contains("pixels"))
        #expect(rig.bedrock.image() == shot.jpeg)  // 1200 px: sent as it is

        // A window at 1x is small: Nova points badly on it and well on the same picture at twice the size.
        let small = Screenshot(jpeg: testJPEG(width: 230, height: 408), pixelSize: CGSize(width: 230, height: 408), frame: CGRect(x: -174, y: -541, width: 230, height: 408))
        let tiny = VisionRig(StubBedrock.says("[500, 250]"))
        let found = try await tiny.vision("us.amazon.nova-2-lite-v1:0").point(at: "the 7 button", in: small)
        #expect(tiny.bedrock.image().flatMap(pixelSize) == CGSize(width: 460, height: 816))
        #expect(found == CGPoint(x: -174 + 115, y: -541 + 102))  // the grid is the whole picture, whatever its size
        // Claude is exact on small pictures: nothing is enlarged for it.
        let exact = VisionRig(StubBedrock.says("[34, 211]"))
        _ = try await exact.vision(claude).point(at: "the 7 button", in: small)
        #expect(exact.bedrock.image() == small.jpeg)
    }

    @Test func aReplyWithoutAPointIsNoPoint() async throws {
        let shot = windowShot()
        func point(_ reply: String, _ model: String = novaPro) async throws -> CGPoint? {
            try await VisionRig(StubBedrock.says(reply)).vision(model).point(at: "it", in: shot)
        }
        #expect(try await point("none") == nil)
        #expect(try await point("None. There is no such button.") == nil)
        #expect(try await point("I can see 3 buttons but not that one.") == nil)  // a number is not a point
        #expect(try await point("[1200, 500]") == nil)  // off the grid
        #expect(try await point("[1300, 100]", claude) == nil)  // off the picture
        #expect(try await point("[-5, 10]", claude) == nil)
        #expect(try await point("") == nil)
        // A box is answered with its middle; bare numbers and round brackets are read too.
        #expect(try await point("[100, 200, 300, 400]") == CGPoint(x: 100 + 0.2 * 600, y: 50 + 0.3 * 400))
        #expect(try await point("500, 500") == CGPoint(x: 400, y: 250))
        #expect(try await point("The point is (500, 500).") == CGPoint(x: 400, y: 250))
        // Reasoning aloud first: the answer is the last point.
        #expect(try await point("Button 2 of 3 is near [10, 10] no, it is at [500, 500]") == CGPoint(x: 400, y: 250))
    }

    @Test func theSizeAClaudeModelSeesIsComputedAsTheServiceDoes() {
        // Known answers from Anthropic's vision guide (standard tier: 1568 px, 1568 visual tokens).
        #expect(VisionImage.claudeSize(width: 1920, height: 1080, maxEdge: 1568, maxTokens: 1568) == (1456, 819))
        #expect(VisionImage.claudeSize(width: 1075, height: 1520, maxEdge: 1568, maxTokens: 1568) == (924, 1307))
        // Within the limits: not resized.
        #expect(VisionImage.claudeSize(width: 1206, height: 1010, maxEdge: 2576, maxTokens: 4784) == (1206, 1010))
        #expect(VisionImage.claudeSize(width: 230, height: 408, maxEdge: 1568, maxTokens: 1568) == (230, 408))
        // Claude 4.7 and later take pictures at 2576 px and 4784 tokens; earlier models at 1568 and 1568.
        for model in ["us.anthropic.claude-haiku-5-5", "anthropic.claude-opus-4-7", "global.anthropic.claude-sonnet-5", "us.anthropic.claude-opus-5-5"] {
            #expect(VisionImage.claudeLimits(model: model) == (2576, 4784), "\(model)")
        }
        for model in ["us.anthropic.claude-haiku-4-5-20251001-v1:0", "anthropic.claude-sonnet-4-6", "anthropic.claude-3-5-sonnet-20241022-v2:0", "anthropic.claude-opus-4-20250514-v1:0", "some-other-model"] {
            #expect(VisionImage.claudeLimits(model: model) == (1568, 1568), "\(model)")
        }
    }

    @Test func failuresAreSaidInPlainWordsWithTheFix() async throws {
        func failure(_ status: Int, _ body: String, model: String = novaPro) async -> SonicError? {
            do {
                _ = try await VisionRig((status, body)).vision(model).ask("What is this?", about: windowShot())
                return nil
            } catch {
                return error as? SonicError
            }
        }
        let denied = await failure(403, #"{"message": "User: arn:aws:sts::111122223333:assumed-role/x is not authorized to perform: bedrock:InvokeModel"}"#)
        #expect(denied?.action == .auth && denied?.description.contains("aws sso login") == true && denied?.description.contains("bedrock:InvokeModel") == true)
        #expect(denied?.description.contains("111122223333") == false)
        let noAccess = await failure(403, #"{"message": "You don't have access to the model with the specified model ID."}"#)
        #expect(noAccess?.action == .fatal && noAccess?.description.contains("request access") == true)
        let unknown = await failure(400, #"{"message": "The provided model identifier is invalid."}"#, model: "us.amazon.nova-9")
        #expect(unknown?.action == .fatal && unknown?.description.contains("does not offer the vision model 'us.amazon.nova-9'") == true)
        let busy = await failure(429, #"{"message": "Too many requests, please wait before trying again."}"#)
        #expect(busy?.action == .retry && busy?.description.contains("busy") == true)
        let broken = await failure(500, "<html>oops</html>")
        #expect(broken?.description == "Bedrock had a problem (HTTP 500). Try again in a moment.")
        let rejected = await failure(400, #"{"message": "The model returned the following errors: `temperature` is deprecated for this model."}"#)
        #expect(rejected?.description.hasPrefix("Bedrock rejected the look at the screen: The model returned") == true)
        let garbled = await failure(200, "not json")
        #expect(garbled?.description == "Bedrock answered with data that could not be read. Try again in a moment.")
        for error in [denied, noAccess, unknown, busy, broken, rejected, garbled] {
            #expect((error?.description.count ?? 999) <= SonicText.maxMessage)
        }

        let offline = VisionRig(StubBedrock.says("x"))
        offline.bedrock.failure = URLError(.notConnectedToInternet)
        await #expect {
            try await offline.vision(novaPro, region: "us-west-2").ask("What is this?", about: windowShot())
        } throws: { error in
            "\(error)" == "Cannot reach bedrock-runtime.us-west-2.amazonaws.com. Check the network connection, then try again."
        }
        offline.bedrock.failure = URLError(.timedOut)
        await #expect {
            try await offline.vision(novaPro).point(at: "it", in: windowShot())
        } throws: { error in
            "\(error)".hasPrefix("Timed out reaching bedrock-runtime.us-east-1.amazonaws.com.")
        }
    }

    @Test func refusedCredentialsAreLookedUpAgainOnceAndNoSignInIsSaidSo() async throws {
        // The cached temporary keys ran out: fresh ones are fetched and the question is asked again.
        let bedrock = StubBedrock([(403, #"{"message": "The security token included in the request is expired"}"#), StubBedrock.says("It is a chart.")])
        let aws = FakeAWS()
        let counter = Counter()
        aws.cli { _ in CLIOutput(status: 0, stdout: #"{"AccessKeyId": "ASIA\#(counter.next())EXAMPLE", "SecretAccessKey": "s"}"#, stderr: "") }
        let vision = BedrockVision(settings: AWSSettings(), model: novaPro, resolver: aws.resolver(), transport: { try await bedrock.send($0) })
        #expect(try await vision.ask("What is this?", about: windowShot()) == "It is a chart.")
        try #require(aws.calls.count == 2 && bedrock.requests.count == 2)
        #expect(bedrock.requests[0].value(forHTTPHeaderField: "authorization")?.contains("ASIA0EXAMPLE") == true)
        #expect(bedrock.requests[1].value(forHTTPHeaderField: "authorization")?.contains("ASIA1EXAMPLE") == true)

        // Refused again with fresh keys: said once, not retried for ever.
        let always = StubBedrock([(403, #"{"message": "not authorized"}"#)])
        let stubborn = BedrockVision(settings: AWSSettings(), model: novaPro, resolver: aws.resolver(), transport: { try await always.send($0) })
        await #expect(throws: SonicError.self) { try await stubborn.ask("What is this?", about: windowShot()) }
        #expect(always.requests.count == 2)

        let nobody = BedrockVision(settings: AWSSettings(), model: novaPro, resolver: FakeAWS().resolver(), transport: { try await always.send($0) })
        await #expect {
            try await nobody.ask("What is this?", about: windowShot())
        } throws: { error in
            "\(error)".contains("aws sso login") && always.requests.count == 2  // nothing was sent
        }
    }

    @Test func theDefaultModelIsTheOneThatPointedBestCalledThroughTheRegionsOwnProfile() async throws {
        #expect(BedrockVision.defaultModel == "anthropic.claude-haiku-5-5")  // a base id: no geography in it
        let rig = VisionRig(StubBedrock.says("ok"))
        _ = try await rig.vision(BedrockVision.defaultModel, region: "us-west-2").ask("What is this?", about: windowShot())
        #expect(rig.bedrock.requests.first?.url?.absoluteString == "https://bedrock-runtime.us-west-2.amazonaws.com/model/us.anthropic.claude-haiku-5-5/converse")
        // Still Claude's handling, whatever the id it is called by.
        #expect(rig.bedrock.body()["additionalModelRequestFields"] == ["thinking": ["type": "disabled"]])
    }
}

@Suite(.timeLimit(.minutes(1))) struct VisionModelTests {
    /// What Stockholm and Tokyo offered on 15 Dec 2026.
    static let stockholm: [(id: String, regions: [String])] = [
        ("eu.amazon.nova-pro-v1:0", ["eu-central-1", "eu-north-1", "eu-west-1", "eu-west-3"]),
        ("global.amazon.nova-2-lite-v1:0", ["eu-north-1"]), ("eu.amazon.nova-2-lite-v1:0", ["eu-central-1", "eu-north-1", "eu-west-1"]),
        ("eu.anthropic.claude-haiku-5-5", ["eu-central-1", "eu-north-1", "eu-west-1"]), ("global.anthropic.claude-haiku-5-5", ["eu-north-1"]),
    ]
    static let tokyo: [(id: String, regions: [String])] = [
        ("apac.amazon.nova-pro-v1:0", ["ap-northeast-1", "ap-northeast-2", "ap-south-1", "ap-southeast-1", "ap-southeast-2"]),
        ("global.amazon.nova-2-lite-v1:0", ["ap-northeast-1"]), ("jp.amazon.nova-2-lite-v1:0", ["ap-northeast-1", "ap-northeast-3"]),
        ("jp.anthropic.claude-haiku-5-5", ["ap-northeast-1", "ap-northeast-3"]), ("global.anthropic.claude-haiku-5-5", ["ap-northeast-1"]),
    ]

    func called(_ model: String, region: String, offered: [(id: String, regions: [String])]) async throws -> String {
        let rig = VisionRig(StubBedrock.says("ok"))
        rig.bedrock.offered = offered
        _ = try await rig.vision(model, region: region).ask("What is this?", about: windowShot())
        return rig.bedrock.called()
    }

    @Test func eachRegionIsCalledThroughTheProfileItOffers() async throws {
        // The geography in front of the id differs by Region and by model: it is read from the Region, not guessed.
        #expect(try await called("anthropic.claude-haiku-5-5", region: "eu-north-1", offered: Self.stockholm) == "eu.anthropic.claude-haiku-5-5")
        #expect(try await called("anthropic.claude-haiku-5-5", region: "ap-northeast-1", offered: Self.tokyo) == "jp.anthropic.claude-haiku-5-5")
        #expect(try await called("amazon.nova-pro-v1:0", region: "ap-northeast-1", offered: Self.tokyo) == "apac.amazon.nova-pro-v1:0")
        #expect(try await called("amazon.nova-2-lite-v1:0", region: "ap-northeast-1", offered: Self.tokyo) == "jp.amazon.nova-2-lite-v1:0")
        // An id written for the United States still works elsewhere.
        #expect(try await called("us.anthropic.claude-haiku-5-5", region: "eu-north-1", offered: Self.stockholm) == "eu.anthropic.claude-haiku-5-5")
        #expect(try await called("us.amazon.nova-pro-v1:0", region: "ap-northeast-1", offered: Self.tokyo) == "apac.amazon.nova-pro-v1:0")
        // An id the Region does offer is the caller's choice and is kept, the global one too.
        #expect(try await called("global.anthropic.claude-haiku-5-5", region: "eu-north-1", offered: Self.stockholm) == "global.anthropic.claude-haiku-5-5")
        // Only a global profile for the model: that one.
        #expect(try await called("amazon.nova-2-lite-v1:0", region: "eu-north-1", offered: [("global.amazon.nova-2-lite-v1:0", ["eu-north-1"])]) == "global.amazon.nova-2-lite-v1:0")
        // Two geographies hold it: the narrower one.
        let two: [(id: String, regions: [String])] = [("apac.x.model-v1:0", ["a", "b", "c", "d"]), ("jp.x.model-v1:0", ["a", "b"]), ("global.x.model-v1:0", ["a"])]
        #expect(try await called("x.model-v1:0", region: "ap-northeast-1", offered: two) == "jp.x.model-v1:0")
        // No profile holds it: the model is called by its own id, as some are.
        #expect(try await called("eu.amazon.titan-image-v9", region: "eu-north-1", offered: Self.stockholm) == "amazon.titan-image-v9")
    }

    @Test func theListIsASignedRequestToTheRegionAndIsReadOnce() async throws {
        let rig = VisionRig(StubBedrock.says("ok"))
        rig.bedrock.offered = Self.stockholm
        rig.bedrock.pageSize = 2  // three pages
        let vision = rig.vision("anthropic.claude-haiku-5-5", region: "eu-north-1")
        _ = try await vision.ask("What is this?", about: windowShot())
        _ = try await vision.point(at: "it", in: windowShot())
        _ = try await rig.vision("anthropic.claude-haiku-5-5", region: "eu-north-1").ask("And this?", about: windowShot())  // another object, the same Region
        try #require(rig.bedrock.requests.count == 3 && rig.bedrock.listings.count == 3)  // three pages, read once
        #expect((0..<3).allSatisfy { rig.bedrock.called($0) == "eu.anthropic.claude-haiku-5-5" })

        let list = try #require(rig.bedrock.listings.first)
        #expect(list.url?.absoluteString == "https://bedrock.eu-north-1.amazonaws.com/inference-profiles?maxResults=1000&type=SYSTEM_DEFINED")
        #expect(list.httpMethod == "GET" && (list.httpBody ?? Data()).isEmpty)
        #expect(rig.bedrock.listings[1].url?.query?.contains("nextToken=2") == true)
        let authorization = try #require(list.value(forHTTPHeaderField: "authorization"))
        #expect(authorization.contains("/eu-north-1/bedrock/aws4_request") && authorization.contains("SignedHeaders=host;x-amz-date"))
        let again = SigV4.signHeaders(
            method: "GET", url: list.url!.absoluteString, body: Data(), credentials: exampleCredentials, region: "eu-north-1",
            service: "bedrock", now: Date(timeIntervalSince1970: try #require(amzTime(list.value(forHTTPHeaderField: "x-amz-date")))))
        #expect(again["authorization"] == authorization)

        // Another Region is asked for its own list.
        rig.bedrock.offered = Self.tokyo
        rig.bedrock.pageSize = 1000
        _ = try await rig.vision("anthropic.claude-haiku-5-5", region: "ap-northeast-1").ask("What is this?", about: windowShot())
        #expect(rig.bedrock.listings.count == 4 && rig.bedrock.called(3) == "jp.anthropic.claude-haiku-5-5")
        #expect(rig.bedrock.listings.last?.url?.host == "bedrock.ap-northeast-1.amazonaws.com")
    }

    @Test func whenTheListCannotBeReadTheLookStillGoesAhead() async throws {
        // This identity may not list inference profiles: what the Region was seen to offer is used, and the list is not asked for on every look.
        let denied = VisionRig(StubBedrock.says("ok"))
        denied.bedrock.listStatus = 403
        let tokyo = denied.vision("anthropic.claude-haiku-5-5", region: "ap-northeast-1")
        _ = try await tokyo.ask("What is this?", about: windowShot())
        _ = try await tokyo.ask("And this?", about: windowShot())
        #expect(denied.bedrock.called(0) == "jp.anthropic.claude-haiku-5-5" && denied.bedrock.called(1) == "jp.anthropic.claude-haiku-5-5")
        #expect(denied.bedrock.listings.count == 1)
        _ = try await denied.vision("amazon.nova-pro-v1:0", region: "ap-northeast-1").ask("What is this?", about: windowShot())
        _ = try await denied.vision("us.amazon.nova-pro-v1:0", region: "us-west-2").ask("What is this?", about: windowShot())
        _ = try await denied.vision("mistral.pixtral-large-2502-v1:0", region: "eu-north-1").ask("What is this?", about: windowShot())
        #expect(denied.bedrock.called(2) == "apac.amazon.nova-pro-v1:0")
        #expect(denied.bedrock.called(3) == "us.amazon.nova-pro-v1:0")  // an id that names its geography: as given
        #expect(denied.bedrock.called(4) == "mistral.pixtral-large-2502-v1:0")  // a model nobody measured: as given

        // An ARN (an application inference profile) is the caller's own choice: nothing is listed for it.
        let own = VisionRig(StubBedrock.says("ok"))
        let arn = "arn:aws:bedrock:us-east-1:111122223333:application-inference-profile/abc123"
        _ = try await own.vision(arn).ask("What is this?", about: windowShot())
        #expect(own.bedrock.listings.isEmpty && own.bedrock.called() == arn)
    }

    @Test func aModelTheRegionDoesNotOfferIsSaidInPlainWords() async throws {
        let rig = VisionRig((400, #"{"message": "The provided model identifier is invalid."}"#))
        rig.bedrock.offered = Self.stockholm
        await #expect {
            try await rig.vision("us.meta.llama9-vision-v1:0", region: "eu-north-1").ask("What is this?", about: windowShot())
        } throws: { error in
            "\(error)" == "Bedrock in eu-north-1 does not offer the vision model 'us.meta.llama9-vision-v1:0'. Choose another model or Region in the settings."
        }
        #expect(rig.bedrock.called() == "meta.llama9-vision-v1:0")  // tried by its own id, without the wrong geography
        let onDemand = VisionRig((400, #"{"message": "Invocation of model ID anthropic.claude-haiku-5-5 with on-demand throughput isn't supported. Retry your request with the ID or ARN of an inference profile that contains this model."}"#))
        onDemand.bedrock.offered = []
        await #expect {
            try await onDemand.vision("anthropic.claude-haiku-5-5", region: "eu-north-1").ask("What is this?", about: windowShot())
        } throws: { error in
            "\(error)".hasPrefix("Bedrock in eu-north-1 does not offer the vision model 'anthropic.claude-haiku-5-5'.")
        }
    }

    @Test func aBaseIdIsTheIdWithoutItsGeography() {
        #expect(VisionModels.base("us.amazon.nova-pro-v1:0") == "amazon.nova-pro-v1:0")
        #expect(VisionModels.base("jp.anthropic.claude-haiku-5-5") == "anthropic.claude-haiku-5-5")
        #expect(VisionModels.base("global.anthropic.claude-haiku-5-5") == "anthropic.claude-haiku-5-5")
        #expect(VisionModels.base("apac.amazon.nova-pro-v1:0") == "amazon.nova-pro-v1:0")
        #expect(VisionModels.base("anthropic.claude-haiku-5-5") == "anthropic.claude-haiku-5-5")
        #expect(VisionModels.base("amazon.nova-2-lite-v1:0") == "amazon.nova-2-lite-v1:0")  // "amazon." is a maker, not a geography
        // A profile that is not active is not offered.
        let reply = Data(#"{"inferenceProfileSummaries": [{"inferenceProfileId": "eu.x.m", "status": "LEGACY", "models": [{"modelArn": "arn:aws:bedrock:eu-north-1::foundation-model/x.m"}]}, {"inferenceProfileId": "global.x.m", "status": "ACTIVE", "models": [{"modelArn": "arn:aws:bedrock:::foundation-model/x.m"}]}]}"#.utf8)
        let offered = try? VisionModels.profiles(in: reply)
        #expect(offered?.profiles.map(\.id) == ["global.x.m"] && offered?.next == nil)
        #expect(VisionModels.choose("x.m", among: offered?.profiles ?? []) == "global.x.m")
        #expect(throws: AWSError.self) { try VisionModels.profiles(in: Data("<html>".utf8)) }
    }
}

/// "20261215T120000Z" as seconds since 1970.
func amzTime(_ text: String?) -> TimeInterval? {
    guard let text else { return nil }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.date(from: text)?.timeIntervalSince1970
}
