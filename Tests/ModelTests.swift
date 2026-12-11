import Foundation
import Testing
@testable import Talkative

@Suite("JSON values")
struct JSONValueTests {
    @Test("Every kind of value survives encoding and decoding")
    func roundTrip() throws {
        let value: JSONValue = [
            "null": nil, "yes": true, "no": false, "integer": 3, "fraction": 1.5, "text": "hi",
            "list": [1, "two", [3]], "nested": ["a": ["b": "c"]],
        ]
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(value.jsonText.utf8))
        #expect(decoded == value)
    }

    @Test("Booleans and numbers are kept apart when decoding")
    func boolsAreNotNumbers() throws {
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(#"[true, 1, 0, false]"#.utf8))
        #expect(decoded == [.bool(true), .number(1), .number(0), .bool(false)])
    }

    @Test("Text output is compact, with sorted keys and whole numbers unpadded")
    func jsonText() {
        let value: JSONValue = ["b": 2, "a": "x/y", "c": 1.5]
        #expect(value.jsonText == #"{"a":"x/y","b":2,"c":1.5}"#)
    }

    @Test("Accessors return nil for the wrong kind")
    func accessors() {
        let value: JSONValue = ["name": "Ara", "speed": 1.5]
        #expect(value["name"]?.stringValue == "Ara")
        #expect(value["speed"]?.numberValue == 1.5)
        #expect(value["name"]?.numberValue == nil)
        #expect(value["missing"] == nil)
        #expect(JSONValue.string("x")["name"] == nil)
    }
}

@Suite("Providers")
struct ProviderTests {
    @Test("Every voice provider has voices with unique ids", arguments: VoiceProvider.allCases)
    func voices(provider: VoiceProvider) {
        let ids = provider.voices.map(\.id)
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Voice ids do not collide across providers")
    func voiceIDsAreGloballyUnique() {
        let ids = VoiceProvider.allCases.flatMap(\.voices).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("The preferred language is one of the offered languages, and all have names")
    func languages() {
        #expect(STTLanguage.all.contains(.preferred))
        #expect(Set(STTLanguage.all.map(\.id)).count == STTLanguage.all.count)
        for language in STTLanguage.all {
            #expect(!language.name.isEmpty)
        }
    }
}

@Suite("App model")
@MainActor
struct AppModelTests {
    @Test("Defaults match the first option of each control")
    func defaults() {
        let model = AppModel()
        #expect(model.voiceProvider == .elevenLabs)
        #expect(model.llmProvider == .claude)
        #expect(model.voice == VoiceProvider.elevenLabs.voices[0])
        #expect(model.speed == 1.0)
        #expect(AppModel.speedRange.contains(model.speed))
    }

    @Test("Changing the voice provider replaces a voice it does not offer")
    func providerChangeResetsVoice() {
        let model = AppModel()
        model.voice = VoiceProvider.elevenLabs.voices[2]
        model.voiceProvider = .xAI
        #expect(model.voice == VoiceProvider.xAI.voices[0])
    }

    @Test("Re-selecting the same provider keeps the chosen voice")
    func sameProviderKeepsVoice() {
        let model = AppModel()
        model.voice = VoiceProvider.elevenLabs.voices[2]
        model.voiceProvider = .elevenLabs
        #expect(model.voice == VoiceProvider.elevenLabs.voices[2])
    }

    @Test("Ingested audio sets the level and the animation's bands, and joins the history")
    func ingest() {
        let model = AppModel()
        #expect(model.audio.spectrum == [Float](repeating: 0, count: 16))
        model.audio.ingest(power: 1, bands: [Float](repeating: 1, count: 16), at: 1)  // 0 dBFS: off the top
        #expect(model.audio.level == 1)
        #expect(model.audio.spectrum == [Float](repeating: 1, count: 16))
        model.audio.ingest(power: 1e-9, at: 1.05)  // -90 dBFS: below the bottom
        #expect(model.audio.level == 0)
        #expect(model.audio.spectrum.count == 16)
        #expect(!model.audio.history.isEmpty)
    }
}
