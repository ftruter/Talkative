import Foundation
import Testing
@testable import Talkative

@Suite("xAI speech client")
struct XAISpeechClientTests {
    @Test("A speech request names the voice, speed and format, and leaves the language to xAI")
    func speechRequest() throws {
        let request = XAIClient(apiKey: "test-key").makeSpeechRequest(text: "Hello.", voiceID: "eve", speed: 1.1)
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/tts")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        #expect(body == [
            "text": "Hello.", "voice_id": "eve", "language": "auto", "speed": 1.1,
            "output_format": ["codec": "mp3", "sample_rate": 44100, "bit_rate": 128_000],
        ])
    }

    @Test("Speech comes back as the audio bytes")
    func speech() async throws {
        let api = StubAPI([audio])
        let data = try await api.xAIClient.speech(text: "Hi", voiceID: "eve", speed: 1)
        #expect(String(decoding: data, as: UTF8.self) == "\"audio-bytes\"")
    }

    @Test("A voices request is a plain GET with a bearer key")
    func voicesRequest() {
        let request = XAIClient(apiKey: "test-key").makeVoicesRequest()
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/tts/voices")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    }

    @Test("Voices are listed in xAI's order")
    func voices() async throws {
        let api = StubAPI([grokVoices([("ara", "Ara"), ("eve", "Eve")])])
        #expect(try await api.xAIClient.voices() == [Voice(id: "ara", name: "Ara"), Voice(id: "eve", name: "Eve")])
        #expect(api.requests.count == 1)
    }

    @Test("A voices reply without a list is an invalid response")
    func invalidVoices() async {
        await #expect(throws: XAIError.invalidResponse) {
            try await StubAPI([(200, ["unexpected": true])]).xAIClient.voices()
        }
    }

    @Test("Speed is split between what xAI can produce and what the player makes up", arguments: [
        (1.0, 1.0, 1.0), (0.7, 0.7, 1.0), (1.5, 1.5, 1.0), (2.0, 1.5, 2.0 / 1.5), (0.5, 0.7, 0.5 / 0.7),
    ])
    func speedSplit(speed: Double, native: Double, playback: Double) {
        let split = XAIClient.split(speed: speed)
        #expect(abs(split.native - native) < 1e-9)
        #expect(abs(split.playback - playback) < 1e-9)
        #expect(abs(split.native * split.playback - speed) < 1e-9)
        #expect(SpeechPlayer.rateRange.contains(split.playback))
    }

    @Test("The error message is read from the body xAI sends", arguments: [
        (404, ["error": "TTS synthesis failed: Voice 'nope' not found"], "TTS synthesis failed: Voice 'nope' not found"),
        (400, ["code": "Client specified an invalid argument", "error": "Incorrect API key provided."],
         "Incorrect API key provided."),
        (400, ["unexpected": true], "HTTP 400"),
    ] as [(Int, JSONValue, String)])
    func errors(status: Int, body: JSONValue, message: String) async {
        let speech = StubAPI([(status, body)])
        await #expect(throws: XAIError.api(status: status, message: message)) {
            try await speech.xAIClient.speech(text: "Hi", voiceID: "nope", speed: 1)
        }
        #expect(speech.requests.count == 1)
        await #expect(throws: XAIError.api(status: status, message: message)) {
            try await StubAPI([(status, body)]).xAIClient.voices()
        }
    }

    @Test("Busy responses are retried", arguments: [429, 500, 503])
    func retries(status: Int) async throws {
        let api = StubAPI([(status, ["error": "busy"]), audio])
        _ = try await api.xAIClient.speech(text: "Hi", voiceID: "eve", speed: 1)
        #expect(api.requests.count == 2)
    }
}

@Suite("Speaking replies with xAI")
@MainActor
struct XAISpeakingTests {
    let model = AppModel()
    let player = StubPlayer()
    static let catalogue: [(id: String, name: String)] = [("ara", "Ara"), ("eve", "Eve"), ("zenith", "Zenith")]

    /// A model that speaks with xAI, with the given xAI responses queued.
    private func speaking(_ responses: [StubAPI.Response]) -> StubAPI {
        let api = StubAPI(responses)
        model.speechPlayer = player
        model.xAIClient = api.xAIClient
        // Loading voices asks every provider; ElevenLabs has nothing to say in these tests.
        model.elevenLabsClient = StubAPI([]).elevenLabsClient
        model.voiceProvider = .xAI
        return api
    }

    @Test("A reply is spoken in the selected xAI voice once it arrives")
    func speaksReply() async throws {
        let api = speaking([grokVoices(Self.catalogue), audio])
        model.voice = VoiceProvider.xAI.voices[1]
        model.claudeClient = StubAPI([reply([text("Hello there.")])]).client
        await model.send("Hi")
        await model.speechTask?.value

        #expect(player.played.count == 1)
        #expect(player.played.first?.rate == 1.0)
        // xAI's audio is MP3, which the player decodes.
        #expect(player.formats == [.mp3])
        #expect(api.requests.map(\.url?.path) == ["/v1/tts/voices", "/v1/tts"])
        // Eve was selected by its starter entry; the real voice of that name is used.
        #expect(api.bodies.last?["voice_id"] == "eve")
        #expect(api.bodies.last?["text"] == "Hello there.")
        #expect(api.bodies.last?["speed"] == 1)
        #expect(model.messages.map(\.role) == [.user, .assistant])
        #expect(!model.isSpeaking)
        #expect(model.canHear)
    }

    @Test("Each sentence of a reply is asked for on its own, in order")
    func sentenceBySentence() async {
        let api = speaking([grokVoices(Self.catalogue), audio, audio])
        model.claudeClient = StubAPI([reply([text("Hello there. How are you?")])]).client
        await model.send("Hi")
        await model.speechTask?.value
        #expect(api.bodies.dropFirst().map { $0["text"] } == ["Hello there.", "How are you?"])
        #expect(player.played.count == 2)
        #expect(model.canHear)
    }

    @Test("Speeds beyond xAI's range are made up by the player", arguments: [(2.0, 1.5), (0.5, 0.7), (1.3, 1.3)])
    func speeds(speed: Double, native: Double) async {
        let api = speaking([grokVoices(Self.catalogue), audio])
        model.speed = speed
        model.speak("Quick.")
        #expect(!model.canHear)
        await model.speechTask?.value
        #expect(api.bodies.last?["speed"] == .number(native))
        #expect(abs((player.played.first?.rate ?? 0) - speed / native) < 1e-9)
        #expect(model.canHear)
    }

    @Test("A speech failure shows as a notice and the reply stays")
    func failure() async {
        _ = speaking([grokVoices(Self.catalogue), (404, ["error": "TTS synthesis failed: Voice 'ara' not found"])])
        model.claudeClient = StubAPI([reply([text("Hello.")])]).client
        await model.send("Hi")
        await model.speechTask?.value
        #expect(model.messages.map(\.role) == [.user, .assistant, .notice])
        #expect(model.messages.last?.text == "xAI reported an error: TTS synthesis failed: Voice 'ara' not found")
        #expect(player.played.isEmpty)
        #expect(model.canHear)
    }

    @Test("Loading voices replaces the starter list and keeps a selection of the same name")
    func loadVoices() async {
        let api = speaking([grokVoices(Self.catalogue)])
        model.voice = VoiceProvider.xAI.voices[1]
        await model.loadVoices()
        #expect(model.voices == [Voice(id: "ara", name: "Ara"), Voice(id: "eve", name: "Eve"), Voice(id: "zenith", name: "Zenith")])
        #expect(model.voice == Voice(id: "eve", name: "Eve"))
        // Asked for once only.
        await model.loadVoices()
        #expect(api.requests.count == 1)
    }

    @Test("Voices loaded while another provider is selected are there on switching to xAI")
    func loadedInBackground() async {
        let api = StubAPI([grokVoices(Self.catalogue)])
        model.speechPlayer = player
        model.xAIClient = api.xAIClient
        model.elevenLabsClient = StubAPI([voicePage([("id-rachel", "Rachel")])]).elevenLabsClient
        await model.loadVoices()
        #expect(model.voice == Voice(id: "id-rachel", name: "Rachel"))
        model.voiceProvider = .xAI
        #expect(model.voice == Voice(id: "ara", name: "Ara"))
    }

    @Test("The tools list and select the loaded xAI voices")
    func tools() async throws {
        _ = speaking([grokVoices(Self.catalogue)])
        await model.loadVoices()
        let listed = try TalkativeTools(model: model).call("list_voices", arguments: [:])
        #expect(listed["voice_provider"] == "xAI")
        #expect(listed["voices"]?.arrayValue?.map { $0["name"] } == ["Ara", "Eve", "Zenith"])
        _ = try TalkativeTools(model: model).call("select_voice", arguments: ["voice": "zenith"])
        #expect(model.voice.id == "zenith")
    }
}
