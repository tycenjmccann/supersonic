// The choices Settings and onboarding offer: Regions, voices and vision
// models. The facts come from the modules that talk to Amazon Bedrock
// (through ModuleFacts in the composition root), so the app can never offer
// a voice or a Region the service would refuse. Only the words shown beside
// them are written here.
import Foundation

enum Catalog {
    // MARK: Regions

    struct Region: Equatable, Identifiable, Sendable {
        let id: String
        /// Where it is, for people who do not know Region codes by heart. Empty when unknown.
        let place: String
    }

    private static let places = [
        "us-east-1": "N. Virginia", "us-west-2": "Oregon", "eu-north-1": "Stockholm", "ap-northeast-1": "Tokyo",
    ]

    /// The Regions where Amazon Nova Sonic runs.
    static let regions: [Region] = ModuleFacts.regions.map { Region(id: $0, place: places[$0] ?? "") }

    static let defaultRegion = regions.first?.id ?? "us-east-1"

    static func isRegion(_ id: String) -> Bool { regions.contains { $0.id == id } }

    // MARK: Voices

    struct Voice: Equatable, Identifiable, Sendable {
        /// What the service is sent: lower case, such as "matthew".
        let id: String
        let name: String
        /// The language and accent it was made for: "English (US)".
        let language: String
    }

    static let voices: [Voice] = ModuleFacts.voices

    static let defaultVoice = ModuleFacts.defaultVoice

    /// A stored voice as an id the service will take. The service refuses a
    /// voice it does not know when a session is set up, so a name left over
    /// from an older build, or typed by hand, must not get that far: it
    /// becomes the default instead of making every session fail.
    static func voice(_ stored: String) -> String {
        let id = stored.trimmingCharacters(in: .whitespaces).lowercased()
        return voices.contains { $0.id == id } ? id : defaultVoice
    }

    // MARK: Vision models

    struct VisionModel: Equatable, Identifiable, Sendable {
        /// The key stored in Settings: `automatic`, or a model id.
        let id: String
        let name: String
        /// One sentence shown under the picker when this one is chosen.
        let note: String
    }

    /// Stored when the user has not picked a vision model: the choice is then left to SonicKit.
    static let automaticVision = "automatic"

    /// The models measured for finding things on screen, as BASE ids: SonicKit works out the right inference
    /// profile for the Region itself, so an id that starts with a geography ("us.") must not be offered.
    /// Any other id can be set by hand: `defaults write app.supersonic.mac vision.model <id>`.
    private static let measured: [(id: String, name: String, note: String)] = [
        ("anthropic.claude-haiku-5-5", "Claude Haiku 5.5", "It found the most things on screen when measured"),
        ("amazon.nova-2-lite-v1:0", "Amazon Nova 2 Lite", "It is quick, and less exact"),
        ("amazon.nova-pro-v1:0", "Amazon Nova Pro", "It is slower, and less exact than Claude Haiku 5.5"),
    ]

    static let visionModels: [VisionModel] = {
        let standard = measured.first { $0.id == ModuleFacts.defaultVisionModel }?.name ?? ModuleFacts.defaultVisionModel
        let automatic = VisionModel(id: automaticVision, name: "Automatic", note: "Automatic uses \(standard), the one SuperSonic is tuned for")
        return [automatic] + measured.map { VisionModel(id: $0.id, name: $0.name, note: $0.note) }
    }()

    /// What a session is given: nil for Automatic, else the stored id.
    static func visionModel(_ stored: String) -> String? {
        let id = stored.trimmingCharacters(in: .whitespaces)
        return id.isEmpty || id == automaticVision ? nil : id
    }
}
