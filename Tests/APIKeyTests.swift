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
        let keys = KeychainKeys(service: "talkative.tests.\(UUID().uuidString)", legacyService: nil, syncs: false)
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

    @Test("A key stored by a version that kept each app's keys apart is moved to the shared place")
    func keychainMovesOldKey() throws {
        let id = UUID().uuidString
        let old = KeychainKeys(service: "talkative.tests.old.\(id)", legacyService: nil, syncs: false)
        let keys = KeychainKeys(service: "talkative.tests.\(id)", legacyService: old.service, syncs: false)
        defer {
            try? old.setKey(nil, for: .xAI)
            try? keys.setKey(nil, for: .xAI)
        }
        try old.setKey("earlier", for: .xAI)
        #expect(keys.key(for: .xAI) == "earlier")
        #expect(old.key(for: .xAI) == nil)
        #expect(KeychainKeys(service: keys.service, legacyService: nil, syncs: false).key(for: .xAI) == "earlier")
        try keys.setKey(nil, for: .xAI)
        #expect(keys.key(for: .xAI) == nil)
    }

    @Test("A key that arrived from another device is noticed, and replaces the client built with the old one")
    func refresh() throws {
        let keys = MemoryKeys([.anthropic: "old"])
        model.keys = keys
        model.claudeClient = ClaudeClient(apiKey: "old")
        model.xAIClient = XAIClient(apiKey: "gone")
        try keys.setKey("new", for: .anthropic)
        try keys.setKey("sk_abc", for: .elevenLabs)
        model.refreshKeys()
        #expect(model.providersWithKey == [.anthropic, .elevenLabs])
        #expect(model.claudeClient == nil)
        #expect(model.xAIClient == nil)
    }

    @Test("Looking again changes nothing when no key has changed")
    func refreshKeepsClients() {
        model.keys = MemoryKeys([.anthropic: "same"])
        model.claudeClient = ClaudeClient(apiKey: "same")
        model.refreshKeys()
        #expect(model.claudeClient != nil)
    }
}
