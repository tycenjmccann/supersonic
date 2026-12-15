import Foundation

/// A voice Nova Sonic can answer in.
public struct NovaSonicVoice: Sendable, Equatable, Identifiable {
    /// What the service is sent: lower case, such as `tiffany`.
    public let id: String
    /// What a person calls it: "Tiffany".
    public let name: String
    /// The language and accent it was made for: "English (US)".
    public let language: String
    /// The locales of that language: `en-US`; two for a voice made for two languages.
    public let locales: [String]
    /// True for a feminine-sounding voice, false for a masculine-sounding one.
    public let feminine: Bool

    /// For a menu: "Tiffany, English (US)".
    public var displayName: String { "\(name), \(language)" }
}

public extension NovaSonicSession {
    /// The voices of `amazon.nova-2-5-sonic`, in the order of the Amazon Nova
    /// guide ("Language support and multilingual capabilities"). The voices
    /// are polyglot: each speaks every supported language, in its own accent.
    /// Every id here was confirmed against the service (us-east-1, 15 Dec
    /// 2026). The service takes ids in lower case only and refuses one it
    /// does not know when the stream is set up.
    static let voices: [NovaSonicVoice] = [
        NovaSonicVoice(id: "tiffany", name: "Tiffany", language: "English (US)", locales: ["en-US"], feminine: true),
        NovaSonicVoice(id: "matthew", name: "Matthew", language: "English (US)", locales: ["en-US"], feminine: false),
        NovaSonicVoice(id: "amy", name: "Amy", language: "English (UK)", locales: ["en-GB"], feminine: true),
        NovaSonicVoice(id: "olivia", name: "Olivia", language: "English (Australia)", locales: ["en-AU"], feminine: true),
        NovaSonicVoice(id: "kiara", name: "Kiara", language: "English (India) and Hindi", locales: ["en-IN", "hi-IN"], feminine: true),
        NovaSonicVoice(id: "arjun", name: "Arjun", language: "English (India) and Hindi", locales: ["en-IN", "hi-IN"], feminine: false),
        NovaSonicVoice(id: "ambre", name: "Ambre", language: "French", locales: ["fr-FR"], feminine: true),
        NovaSonicVoice(id: "florian", name: "Florian", language: "French", locales: ["fr-FR"], feminine: false),
        NovaSonicVoice(id: "beatrice", name: "Beatrice", language: "Italian", locales: ["it-IT"], feminine: true),
        NovaSonicVoice(id: "lorenzo", name: "Lorenzo", language: "Italian", locales: ["it-IT"], feminine: false),
        NovaSonicVoice(id: "tina", name: "Tina", language: "German", locales: ["de-DE"], feminine: true),
        NovaSonicVoice(id: "lennart", name: "Lennart", language: "German", locales: ["de-DE"], feminine: false),
        NovaSonicVoice(id: "lupe", name: "Lupe", language: "Spanish (US)", locales: ["es-US"], feminine: true),
        NovaSonicVoice(id: "carlos", name: "Carlos", language: "Spanish (US)", locales: ["es-US"], feminine: false),
        NovaSonicVoice(id: "carolina", name: "Carolina", language: "Portuguese (Brazil)", locales: ["pt-BR"], feminine: true),
        NovaSonicVoice(id: "leo", name: "Leo", language: "Portuguese (Brazil)", locales: ["pt-BR"], feminine: false),
    ]
}
