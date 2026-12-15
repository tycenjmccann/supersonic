// Which model id to call in a Region. Most vision models on Amazon Bedrock
// are reached through an inference profile, and its id starts with a
// geography that differs by Region and by model: in Tokyo, Claude Haiku 5.5
// is `jp.anthropic.claude-haiku-5-5` while Amazon Nova Pro is
// `apac.amazon.nova-pro-v1:0`. A `us.` id fails outside the United States.
// So the id is worked out from what the Region itself offers, once.
import Foundation

/// One inference profile a Region offers: its id and the models behind it.
struct InferenceProfile: Equatable, Sendable {
    let id: String
    /// Base model ids, such as `anthropic.claude-haiku-5-5`.
    let models: Set<String>
    /// How many Regions it may send a request to (a global profile: all of them).
    let reach: Int
}

actor VisionModels {
    static let shared = VisionModels()
    /// A list that could not be read is asked for again after this long.
    static let retryAfter: TimeInterval = 60

    private var known: [String: String] = [:]
    private var failedAt: [String: Date] = [:]

    private static let geography = try! NSRegularExpression(pattern: #"^(us|eu|apac|jp|au|ca|us-gov|global)\."#)

    /// A model id without the geography of an inference profile: `us.amazon.nova-pro-v1:0` is `amazon.nova-pro-v1:0`.
    static func base(_ model: String) -> String {
        geography.stringByReplacingMatches(in: model, range: NSRange(model.startIndex..., in: model), withTemplate: "")
    }

    /// The id to call for `model` among what a Region offers.
    ///
    /// The id as given, when the Region offers exactly that. Else the profile
    /// that keeps requests inside the Region's own geography (the narrowest
    /// one, if there are several), else the global one. When no profile holds
    /// the model, its base id: some models are called directly in a Region.
    static func choose(_ model: String, among offered: [InferenceProfile]) -> String {
        if offered.contains(where: { $0.id == model }) { return model }
        let wanted = base(model)
        let fitting = offered.filter { $0.models.contains(wanted) }
        let local = fitting.filter { !$0.id.hasPrefix("global.") }.sorted { ($0.reach, $0.id) < ($1.reach, $1.id) }
        return local.first?.id ?? fitting.first?.id ?? wanted
    }

    /// What the four Regions with Nova Sonic offered on 15 Dec 2026, for the
    /// models measured for this app. Used only when a Region's own list
    /// cannot be read.
    static let seen: [String: [String: String]] = [
        "us-east-1": ["anthropic.claude-haiku-5-5": "us.", "amazon.nova-pro-v1:0": "us.", "amazon.nova-2-lite-v1:0": "us."],
        "us-west-2": ["anthropic.claude-haiku-5-5": "us.", "amazon.nova-pro-v1:0": "us.", "amazon.nova-2-lite-v1:0": "us."],
        "eu-north-1": ["anthropic.claude-haiku-5-5": "eu.", "amazon.nova-pro-v1:0": "eu.", "amazon.nova-2-lite-v1:0": "eu."],
        "ap-northeast-1": ["anthropic.claude-haiku-5-5": "jp.", "amazon.nova-pro-v1:0": "apac.", "amazon.nova-2-lite-v1:0": "jp."],
    ]

    /// The id to use when the Region could not be asked: the id as given if
    /// it names a geography, else what that Region was seen to offer.
    static func unlisted(_ model: String, region: String) -> String {
        guard base(model) == model, let geography = seen[region]?[model] else { return model }
        return geography + model
    }

    /// The id to call for `model` in `region`, asking the Region once. When
    /// its list cannot be read (no permission for
    /// bedrock:ListInferenceProfiles, no network), it is asked again a
    /// minute later and `unlisted` answers meanwhile.
    func id(for model: String, region: String, list: @Sendable () async throws -> [InferenceProfile]) async -> String {
        if model.hasPrefix("arn:") { return model }  // an application inference profile or a provisioned model: the caller's own choice
        let key = "\(region) \(model)"
        if let id = known[key] { return id }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < Self.retryAfter { return Self.unlisted(model, region: region) }
        do {
            let id = Self.choose(model, among: try await list())
            known[key] = id
            failedAt[key] = nil
            return id
        } catch {
            failedAt[key] = Date()
            return Self.unlisted(model, region: region)
        }
    }

    /// The profiles in a ListInferenceProfiles reply, the active ones.
    static func profiles(in data: Data) throws -> (profiles: [InferenceProfile], next: String?) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let summaries = object["inferenceProfileSummaries"] as? [[String: Any]]
        else { throw AWSError("Bedrock's list of inference profiles could not be read") }
        let profiles = summaries.compactMap { summary -> InferenceProfile? in
            guard let id = summary["inferenceProfileId"] as? String, (summary["status"] as? String ?? "ACTIVE") == "ACTIVE" else { return nil }
            let arns = (summary["models"] as? [[String: Any]] ?? []).compactMap { $0["modelArn"] as? String }
            // arn:aws:bedrock:us-east-1::foundation-model/anthropic.claude-haiku-5-5
            let models = Set(arns.compactMap { $0.components(separatedBy: "foundation-model/").last })
            return InferenceProfile(id: id, models: models, reach: id.hasPrefix("global.") ? Int.max : arns.count)
        }
        return (profiles, object["nextToken"] as? String)
    }
}
