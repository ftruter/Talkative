import Foundation
import Testing
@testable import Talkative

@Suite("API keys")
@MainActor
struct APIKeyTests {
    let model = AppModel()

    @Test("A new model has no keys, and says which one is missing")
    func noKeys() async {
        #expect(model.providersWithKey.isEmpty)
        await model.send("Hi")
        #expect(model.messages.last?.text == ClaudeError.missingKey.localizedDescription)
    }

    @Test("An entered key is trimmed, stored and reported as present")
    func store() throws {
        try model.setKey("  sk-ant-abc\n", for: .anthropic)
        #expect(model.keys.key(for: .anthropic) == "sk-ant-abc")
        #expect(model.providersWithKey == [.anthropic])
    }

    @Test("A blank key removes the stored one")
    func remove() throws {
        try model.setKey("xai-abc", for: .xAI)
        try model.setKey("  ", for: .xAI)
        #expect(model.keys.key(for: .xAI) == nil)
        #expect(model.providersWithKey.isEmpty)
    }

    @Test("Keys already in the store are reported as present")
    func existingKeys() {
        model.keys = MemoryKeys([.elevenLabs: "sk_abc"])
        #expect(model.providersWithKey == [.elevenLabs])
    }

    @Test("A new key replaces the client built with the old one")
    func replacesClients() throws {
        model.claudeClient = ClaudeClient(apiKey: "old")
        model.xAIClient = XAIClient(apiKey: "old")
        model.elevenLabsClient = ElevenLabsClient(apiKey: "old")
        for provider in APIKeyProvider.allCases {
            try model.setKey("new", for: provider)
        }
        #expect(model.claudeClient == nil)
        #expect(model.xAIClient == nil)
        #expect(model.elevenLabsClient == nil)
    }

    @Test("A conversation carries on with the new key")
    func conversationSurvivesNewKey() async throws {
        model.claudeClient = StubAPI([(200, ["content": [["type": "text", "text": "One"]], "stop_reason": "end_turn"])]).client
        await model.send("First")
        try model.setKey("sk-ant-new", for: .anthropic)
        let api = StubAPI([(200, ["content": [["type": "text", "text": "Two"]], "stop_reason": "end_turn"])])
        model.claudeClient = api.client
        await model.send("Second")
        #expect(model.messages.last?.text == "Two")
        // The restarted conversation was given the earlier exchange.
        #expect("\(api.bodies[0])".contains("First"))
    }

    @Test("The Keychain stores, replaces and removes a key")
    func keychain() throws {
        let keys = KeychainKeys(service: "talkative.tests.\(UUID().uuidString)")
        defer { try? keys.setKey(nil, for: .anthropic) }
        #expect(keys.key(for: .anthropic) == nil)
        try keys.setKey("first", for: .anthropic)
        #expect(keys.key(for: .anthropic) == "first")
        try keys.setKey("second", for: .anthropic)
        #expect(keys.key(for: .anthropic) == "second")
        #expect(keys.key(for: .xAI) == nil)
        try keys.setKey(nil, for: .anthropic)
        #expect(keys.key(for: .anthropic) == nil)
        try keys.setKey(nil, for: .anthropic)  // removing a missing key is not an error
    }
}
