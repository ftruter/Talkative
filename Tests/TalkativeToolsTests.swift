import Foundation
import Testing
@testable import Talkative

@Suite("Tools")
@MainActor
struct TalkativeToolsTests {
    let model = AppModel()
    var tools: TalkativeTools { TalkativeTools(model: model) }

    /// 20 s of audio: a -60 dBFS background with speech at -20 dBFS from 10 s to 15 s.
    private func captureSampleAudio() {
        for frame in 0..<400 {
            let time = Double(frame) / 20
            let level = time >= 10 && time < 15 ? -20.0 : -60.0
            model.audio.ingest(power: Float(pow(10, level / 10)), at: 1000 + time)
        }
    }

    private func message(_ body: () throws -> JSONValue) -> String? {
        do {
            _ = try body()
            return nil
        } catch {
            return (error as? ToolError)?.message
        }
    }

    // MARK: Definitions

    @Test("The six README tools are defined, each with an object schema")
    func definitions() {
        let names = TalkativeTools.definitions.map(\.name)
        #expect(names == [
            "get_average_noise_level", "get_average_signal_to_noise", "select_provider",
            "select_voice", "list_voices", "set_voice_speed",
        ])
        for tool in TalkativeTools.definitions {
            #expect(!tool.description.isEmpty)
            #expect(tool.inputSchema["type"] == "object")
        }
    }

    // MARK: Noise

    @Test("Noise level averages over the conversation when it is shorter than requested")
    func noiseLevel() throws {
        captureSampleAudio()
        let result = try tools.call("get_average_noise_level", arguments: ["seconds": 3600])
        #expect(result["noise_level_dbfs"] == -60)
        #expect(result["seconds_averaged"] == 20)
    }

    @Test("Noise level honours a shorter window")
    func noiseLevelWindow() throws {
        captureSampleAudio()
        let result = try tools.call("get_average_noise_level", arguments: ["seconds": 4])
        #expect(result["seconds_averaged"] == 4)
    }

    @Test("Signal to noise reports the ratio and both levels")
    func signalToNoise() throws {
        captureSampleAudio()
        let result = try tools.call("get_average_signal_to_noise", arguments: ["seconds": 3600])
        #expect(result["signal_to_noise_db"] == 40)
        #expect(result["signal_level_dbfs"] == -20)
        #expect(result["noise_level_dbfs"] == -60)
    }

    @Test("Signal to noise fails when no speech is in the window")
    func signalToNoiseWithoutSpeech() {
        captureSampleAudio()
        #expect(throws: ToolError.self) {
            try tools.call("get_average_signal_to_noise", arguments: ["seconds": 4])
        }
    }

    @Test("Noise tools fail before any audio is captured",
          arguments: ["get_average_noise_level", "get_average_signal_to_noise"])
    func noAudio(tool: String) {
        #expect(message { try tools.call(tool, arguments: ["seconds": 10]) }
            == "No microphone audio has been captured yet.")
    }

    @Test("Seconds must be a number from 1 to 3600",
          arguments: [[:], ["seconds": 0], ["seconds": 3601], ["seconds": "ten"]] as [JSONValue])
    func invalidSeconds(arguments: JSONValue) {
        captureSampleAudio()
        #expect(throws: ToolError.self) {
            try tools.call("get_average_noise_level", arguments: arguments)
        }
    }

    // MARK: Providers

    @Test("Selecting a voice provider also moves to one of its voices",
          arguments: ["xAI", "xai", "XAI"])
    func selectVoiceProvider(name: String) throws {
        let result = try tools.call("select_provider", arguments: ["kind": "voice", "provider": .string(name)])
        #expect(model.voiceProvider == .xAI)
        #expect(VoiceProvider.xAI.voices.contains(model.voice))
        #expect(result["voice_provider"] == "xAI")
    }

    @Test("Selecting an LLM provider", arguments: zip(["Siri", "claude", "xAI"], [LLMProvider.siri, .claude, .xAI]))
    func selectLLMProvider(name: String, expected: LLMProvider) throws {
        model.llmProviders = LLMProvider.allCases
        model.llmProvider = expected == .claude ? .siri : .claude
        _ = try tools.call("select_provider", arguments: ["kind": "llm", "provider": .string(name)])
        #expect(model.llmProvider == expected)
    }

    @Test("An unknown provider is refused and names the choices")
    func unknownProvider() {
        model.llmProviders = LLMProvider.allCases
        let text = message { try tools.call("select_provider", arguments: ["kind": "llm", "provider": "GPT"]) }
        #expect(text == "\"GPT\" is not available. Choose Claude, Siri, or xAI.")
        #expect(model.llmProvider == .claude)
    }

    @Test("A provider that cannot work on this device is refused and not named as a choice")
    func unusableProvider() {
        model.llmProviders = [.claude, .xAI]
        let text = message { try tools.call("select_provider", arguments: ["kind": "llm", "provider": "Siri"]) }
        #expect(text == "\"Siri\" is not available. Choose Claude or xAI.")
        #expect(model.llmProvider == .claude)
    }

    @Test("Siri is an LLM provider, not a voice provider")
    func providerKindsAreSeparate() {
        #expect(throws: ToolError.self) {
            try tools.call("select_provider", arguments: ["kind": "voice", "provider": "Siri"])
        }
        #expect(model.voiceProvider == .elevenLabs)
    }

    @Test("An unknown kind is refused")
    func unknownKind() {
        #expect(throws: ToolError.self) {
            try tools.call("select_provider", arguments: ["kind": "stt", "provider": "xAI"])
        }
    }

    // MARK: Voices

    @Test("Listing voices reports the current provider's voices and the selection")
    func listVoices() throws {
        let result = try tools.call("list_voices", arguments: [:])
        #expect(result["voice_provider"] == "ElevenLabs")
        #expect(result["selected"] == .string(model.voice.name))
        guard case .array(let voices)? = result["voices"] else {
            Issue.record("voices is not an array")
            return
        }
        #expect(voices.count == VoiceProvider.elevenLabs.voices.count)
        #expect(voices.first?["name"] == "Rachel")
    }

    @Test("Selecting a voice by name or id, ignoring case", arguments: ["Bella", "bella", "elevenLabs.bella"])
    func selectVoice(voice: String) throws {
        _ = try tools.call("select_voice", arguments: ["voice": .string(voice)])
        #expect(model.voice.name == "Bella")
    }

    @Test("A voice from the other provider is refused")
    func voiceFromOtherProvider() {
        let before = model.voice
        #expect(throws: ToolError.self) {
            try tools.call("select_voice", arguments: ["voice": "Ara"])
        }
        #expect(model.voice == before)
    }

    // MARK: Speed

    @Test("Setting the speed", arguments: [0.5, 1.0, 1.5, 2.0])
    func setSpeed(speed: Double) throws {
        let result = try tools.call("set_voice_speed", arguments: ["speed": .number(speed)])
        #expect(model.speed == speed)
        #expect(result["speed"] == .number(speed))
    }

    @Test("Speed snaps to the nearest tenth")
    func speedSnaps() throws {
        _ = try tools.call("set_voice_speed", arguments: ["speed": 1.26])
        #expect(abs(model.speed - 1.3) < 1e-9)
    }

    @Test("Speed outside the range is refused and leaves the setting alone",
          arguments: [0.0, 0.4, 2.1, -1.0])
    func speedOutOfRange(speed: Double) {
        model.speed = 1.2
        #expect(throws: ToolError.self) {
            try tools.call("set_voice_speed", arguments: ["speed": .number(speed)])
        }
        #expect(model.speed == 1.2)
    }

    @Test("An unknown tool is refused")
    func unknownTool() {
        #expect(message { try tools.call("make_coffee", arguments: [:]) } == "Unknown tool: make_coffee")
    }
}
