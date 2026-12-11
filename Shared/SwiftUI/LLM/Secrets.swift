import Foundation

/// API keys copied into the app from `.secrets.json` at build time (see README, "API keys").
struct Secrets: Sendable, Equatable {
    var elevenLabs: String?
    var xAI: String?
    var anthropic: String?

    /// The bundled keys, or empty if the app was built without a `.secrets.json`.
    static func load(from bundle: Bundle = .main) -> Secrets {
        guard let url = bundle.url(forResource: "Secrets", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return Secrets() }
        return Secrets(json: data)
    }

    init(elevenLabs: String? = nil, xAI: String? = nil, anthropic: String? = nil) {
        self.elevenLabs = elevenLabs
        self.xAI = xAI
        self.anthropic = anthropic
    }

    init(json: Data) {
        let keys = (try? JSONDecoder().decode(JSONValue.self, from: json))?["ApiKeys"]
        func key(_ name: String) -> String? {
            // Skip blanks and the "sk-ant-..." style placeholders from the README.
            guard let value = keys?[name]?.stringValue, !value.isEmpty, !value.hasSuffix("...") else { return nil }
            return value
        }
        self.init(elevenLabs: key("ElevenLabs"), xAI: key("xAI"), anthropic: key("Anthropic"))
    }
}
