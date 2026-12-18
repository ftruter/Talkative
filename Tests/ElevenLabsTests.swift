import Foundation
import Testing
@testable import Talkative

@Suite("ElevenLabs client")
struct ElevenLabsClientTests {
    @Test("A speech request names the voice, model, format and speed")
    func speechRequest() throws {
        let request = ElevenLabsClient(apiKey: "test-key").makeSpeechRequest(text: "Hello.", voiceID: "voice123", speed: 1.1)
        #expect(request.url?.absoluteString
            == "https://api.elevenlabs.io/v1/text-to-speech/voice123?output_format=mp3_44100_128")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        #expect(body == ["text": "Hello.", "model_id": "eleven_flash_v2_5", "voice_settings": ["speed": 1.1]])
    }

    @Test("Speech comes back as the audio bytes")
    func speech() async throws {
        let api = StubAPI([audio])
        let data = try await api.elevenLabsClient.speech(text: "Hi", voiceID: "v", speed: 1)
        #expect(String(decoding: data, as: UTF8.self) == "\"mp3-bytes\"")
    }

    @Test("A voices request asks for full pages and carries the page token")
    func voicesRequest() {
        let client = ElevenLabsClient(apiKey: "test-key")
        let first = client.makeVoicesRequest(pageToken: nil)
        #expect(first.url?.absoluteString == "https://api.elevenlabs.io/v2/voices?page_size=100")
        #expect(first.httpMethod == "GET")
        #expect(first.value(forHTTPHeaderField: "xi-api-key") == "test-key")
        #expect(client.makeVoicesRequest(pageToken: "abc").url?.query == "page_size=100&next_page_token=abc")
    }

    @Test("Voices are gathered across pages, with spoken-style names")
    func voices() async throws {
        let api = StubAPI([
            voicePage([("id1", "Bella - Professional, Bright, Warm"), ("id2", "Roger - Laid-Back")], next: "page2"),
            voicePage([("id3", "George")]),
        ])
        #expect(try await api.elevenLabsClient.voices() == [
            Voice(id: "id1", name: "Bella"), Voice(id: "id2", name: "Roger"), Voice(id: "id3", name: "George"),
        ])
        #expect(api.requests.count == 2)
        #expect(api.requests.last?.url?.query?.contains("next_page_token=page2") == true)
    }

    @Test("Voices that would share a short name keep their full names")
    func duplicateNames() {
        let voices = ElevenLabsClient.named([("a", "Sam - Calm"), ("b", "Sam - Lively"), ("c", "Lily - Velvety")])
        #expect(voices.map(\.name) == ["Sam - Calm", "Sam - Lively", "Lily"])
    }

    @Test("Speed is split between what the model can produce and what the player makes up", arguments: [
        (1.0, 1.0, 1.0), (0.7, 0.7, 1.0), (1.2, 1.2, 1.0), (2.0, 1.2, 2.0 / 1.2), (0.5, 0.7, 0.5 / 0.7),
    ])
    func speedSplit(speed: Double, native: Double, playback: Double) {
        let split = ElevenLabsClient.split(speed: speed)
        #expect(abs(split.native - native) < 1e-9)
        #expect(abs(split.playback - playback) < 1e-9)
        #expect(abs(split.native * split.playback - speed) < 1e-9)
        #expect(SpeechPlayer.rateRange.contains(split.playback))
    }

    @Test("The error message is found in each shape ElevenLabs uses", arguments: [
        (["detail": ["code": "voice_not_found", "message": "No such voice."]], "No such voice.", "voice_not_found"),
        (["detail": "Plain text."], "Plain text.", nil),
        (["detail": [["loc": ["body"], "msg": "Field required.", "type": "missing"]]], "Field required.", nil),
        (["unexpected": true], "HTTP 404", nil),
    ] as [(JSONValue, String, String?)])
    func errorShapes(body: JSONValue, message: String, code: String?) async {
        let api = StubAPI([(404, body)])
        await #expect(throws: ElevenLabsError.api(status: 404, code: code, message: message)) {
            try await api.elevenLabsClient.speech(text: "Hi", voiceID: "v", speed: 1)
        }
        #expect(api.requests.count == 1)
    }

    @Test("Busy responses are retried", arguments: [429, 500, 503])
    func retries(status: Int) async throws {
        let api = StubAPI([(status, ["detail": "busy"]), audio])
        _ = try await api.elevenLabsClient.speech(text: "Hi", voiceID: "v", speed: 1)
        #expect(api.requests.count == 2)
    }

    @Test("A voices reply without a list is an invalid response")
    func invalidVoices() async {
        let api = StubAPI([(200, ["unexpected": true])])
        await #expect(throws: ElevenLabsError.invalidResponse) {
            try await api.elevenLabsClient.voices()
        }
    }

    @Test("Errors read as sentences for the conversation view")
    func descriptions() {
        #expect(ElevenLabsError.missingKey.localizedDescription.contains("API keys in the controls"))
        #expect(ElevenLabsError.api(status: 401, code: nil, message: "x").localizedDescription.contains("rejected"))
        #expect(ElevenLabsError.api(status: 400, code: nil, message: "Bad thing").localizedDescription
            == "ElevenLabs could not speak: Bad thing")
    }
}

@Suite("Speaking replies")
@MainActor
struct SpeakingTests {
    let model = AppModel()
    let player = StubPlayer()
    static let catalogue: [(id: String, name: String)] = [("id-bella", "Bella - Bright"), ("id-rachel", "Rachel - Calm")]

    /// A model that speaks, with the given ElevenLabs responses queued.
    private func speaking(_ responses: [StubAPI.Response]) -> StubAPI {
        let api = StubAPI(responses)
        model.speechPlayer = player
        model.elevenLabsClient = api.elevenLabsClient
        return api
    }

    @Test("A reply is spoken in the selected voice once it arrives")
    func speaksReply() async throws {
        let api = speaking([voicePage(Self.catalogue), audio])
        model.claudeClient = StubAPI([reply([text("Hello there.")])]).client
        await model.send("Hi")
        await model.speechTask?.value

        #expect(player.played.count == 1)
        #expect(player.played.first?.rate == 1.0)
        let request = try #require(api.requests.last)
        // Rachel was selected by its starter entry; the real voice of that name is used.
        #expect(request.url?.path == "/v1/text-to-speech/id-rachel")
        #expect(api.bodies.last?["text"] == "Hello there.")
        #expect(model.messages.map(\.role) == [.user, .assistant])
        #expect(!model.isSpeaking)
    }

    @Test("Speeds beyond the model's range are made up by the player")
    func fastSpeech() async {
        let api = speaking([voicePage(Self.catalogue), audio])
        model.speed = 2.0
        model.speak("Quick.")
        await model.speechTask?.value
        #expect(api.bodies.last?["voice_settings"] == ["speed": 1.2])
        #expect(abs((player.played.first?.rate ?? 0) - 2.0 / 1.2) < 1e-9)
    }

    @Test("Without a player nothing is fetched or spoken")
    func silentByDefault() async {
        let api = StubAPI([voicePage(Self.catalogue), audio])
        model.elevenLabsClient = api.elevenLabsClient
        await model.loadVoices()
        model.speak("Hello.")
        await model.speechTask?.value
        #expect(api.requests.isEmpty)
        #expect(model.voices == VoiceProvider.elevenLabs.voices)
    }

    @Test("Replies are not spoken while the voice provider is one without speech")
    func otherVoiceProvider() async {
        let api = speaking([audio])
        model.voiceProvider = .xAI
        model.speak("Hello.")
        await model.speechTask?.value
        #expect(api.requests.isEmpty)
        #expect(player.played.isEmpty)
    }

    @Test("A speech failure shows as a notice and the reply stays")
    func failure() async {
        _ = speaking([voicePage(Self.catalogue), (401, ["detail": ["code": "unauthorized", "message": "Invalid API key"]])])
        model.claudeClient = StubAPI([reply([text("Hello.")])]).client
        await model.send("Hi")
        await model.speechTask?.value
        #expect(model.messages.map(\.role) == [.user, .assistant, .notice])
        #expect(model.messages.last?.text.contains("ElevenLabs API key was rejected") == true)
        #expect(player.played.isEmpty)
    }

    @Test("Sending a new message stops what is being spoken")
    func interrupts() async {
        _ = speaking([voicePage(Self.catalogue), audio, audio])
        model.claudeClient = StubAPI([reply([text("One.")]), reply([text("Two.")])]).client
        await model.send("first")
        await model.speechTask?.value
        let before = player.stops
        await model.send("second")
        #expect(player.stops > before)
    }

    @Test("Loading voices replaces the starter list and keeps a selection of the same name")
    func loadVoices() async {
        let api = speaking([voicePage(Self.catalogue)])
        #expect(model.voice.name == "Rachel")
        await model.loadVoices()
        #expect(model.voices == [Voice(id: "id-bella", name: "Bella"), Voice(id: "id-rachel", name: "Rachel")])
        #expect(model.voice == Voice(id: "id-rachel", name: "Rachel"))
        // Asked for once only.
        await model.loadVoices()
        #expect(api.requests.count == 1)
    }

    @Test("A selection the real list lacks moves to its first voice")
    func loadVoicesReselects() async {
        _ = speaking([voicePage([("id-george", "George"), ("id-lily", "Lily")])])
        await model.loadVoices()
        #expect(model.voice == Voice(id: "id-george", name: "George"))
    }

    @Test("The tools list and select the loaded voices")
    func tools() async throws {
        _ = speaking([voicePage(Self.catalogue)])
        await model.loadVoices()
        let listed = try TalkativeTools(model: model).call("list_voices", arguments: [:])
        #expect(listed["voices"]?.arrayValue?.map { $0["name"] } == ["Bella", "Rachel"])
        _ = try TalkativeTools(model: model).call("select_voice", arguments: ["voice": "bella"])
        #expect(model.voice.id == "id-bella")
    }

    @Test("Switching voice provider and back returns to the loaded voices")
    func providerRoundTrip() async {
        _ = speaking([voicePage(Self.catalogue)])
        await model.loadVoices()
        model.voiceProvider = .xAI
        #expect(model.voices == VoiceProvider.xAI.voices)
        model.voiceProvider = .elevenLabs
        #expect(model.voice.id == "id-bella")
    }
}
