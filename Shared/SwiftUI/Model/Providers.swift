import Foundation

/// A text-to-speech voice offered by a voice provider.
struct Voice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

enum VoiceProvider: String, CaseIterable, Identifiable, Sendable {
    case elevenLabs, xAI

    var id: Self { self }

    var name: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .xAI: "xAI"
        }
    }

    /// Starter catalogue, shown until the provider's own list has been fetched (see `AppModel.voices`).
    var voices: [Voice] {
        let names = switch self {
        case .elevenLabs: ["Rachel", "Adam", "Bella", "Antoni", "Domi", "Elli", "Josh", "Sam"]
        case .xAI: ["Ara", "Eve", "Leo", "Rex", "Sal"]
        }
        return names.map { Voice(id: "\(rawValue).\($0.lowercased())", name: $0) }
    }
}

enum LLMProvider: String, CaseIterable, Identifiable, Sendable {
    case claude, siri, xAI

    var id: Self { self }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .siri: "Siri"
        case .xAI: "xAI"
        }
    }

    /// The providers that can work on this device. Siri is left out where it never can, so the
    /// controls and the `select_provider` tool do not offer it there.
    static let usable: [LLMProvider] = allCases.filter { $0 != .siri || Siri.canWork }
}

/// A speech-to-text language, identified by its BCP 47 tag.
struct STTLanguage: Identifiable, Hashable, Sendable {
    let id: String

    var name: String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }

    static let all: [STTLanguage] = [
        "en-US", "en-GB", "en-AU", "en-ZA", "es-ES", "es-MX", "fr-FR", "de-DE", "it-IT", "pt-BR",
        "nl-NL", "sv-SE", "pl-PL", "tr-TR", "hi-IN", "ar-SA", "ja-JP", "ko-KR", "zh-CN",
    ].map(STTLanguage.init)

    /// The device's language when supported, otherwise US English.
    static var preferred: STTLanguage {
        let current = Locale.current.identifier(.bcp47)
        return all.first { $0.id == current } ?? all[0]
    }
}

struct Message: Identifiable, Hashable, Sendable {
    enum Role: Sendable {
        case user, assistant
        /// Something the app itself needs to say, such as an error.
        case notice
    }

    let id = UUID()
    let role: Role
    /// Grows while an assistant's reply is arriving.
    var text: String
    /// Which LLM wrote an assistant message.
    var author: String?
}
