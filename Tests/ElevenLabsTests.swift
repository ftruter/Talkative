import Foundation
import Testing
@testable import Talkative

@Suite("ElevenLabs client")
struct ElevenLabsClientTests {
    @Test("A speech request names the voice, model, format and speed")
    func speechRequest() throws {
        let request = ElevenLabsClient(apiKey: "test-key").makeSpeechRequest(text: "Hello.", voiceID: "voice123", speed: 1.1)
        #expect(request.url?.absoluteString
            == "https://api.elevenlabs.io/v1/text-to-speech/voice123/stream?output_format=pcm_24000")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(request.httpBody))
        #expect(body == ["text": "Hello.", "model_id": "eleven_flash_v2_5", "voice_settings": ["speed": 1.1]])

        let later = ElevenLabsClient(apiKey: "k").makeSpeechRequest(text: "Bye.", previousText: "Hello.", voiceID: "v", speed: 1)
        #expect(try JSONDecoder().decode(JSONValue.self, from: try #require(later.httpBody))["previous_text"] == "Hello.")
    }

    @Test("Speech comes back as the audio bytes")
    func speech() async throws {
        let api = StubAPI([audio])
        let data = try await LLMTransport.collect(api.elevenLabsClient.speech(text: "Hi", voiceID: "v", speed: 1))
        #expect(String(decoding: data, as: UTF8.self) == "\"audio-bytes\"")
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
            == "ElevenLabs reported an error: Bad thing")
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
        // Loading voices asks every provider; xAI has nothing to say in these tests.
        model.xAIClient = StubAPI([]).xAIClient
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
        #expect(request.url?.path == "/v1/text-to-speech/id-rachel/stream")
        #expect(api.bodies.last?["text"] == "Hello there.")
        #expect(model.messages.map(\.role) == [.user, .assistant])
        #expect(!model.isSpeaking)
    }

    @Test("Each sentence is fetched and played on its own, in order, and told what came before it")
    func sentenceBySentence() async throws {
        let api = speaking([voicePage(Self.catalogue), audio, audio, audio])
        model.claudeClient = StubAPI([reply([text("Hello there. How are you today? Good")])]).client
        await model.send("Hi")
        await model.speechTask?.value

        let spoken = api.bodies.dropFirst()
        #expect(spoken.map { $0["text"] } == ["Hello there.", "How are you today?", "Good"])
        #expect(spoken.map { $0["previous_text"] } == [nil, "Hello there.", "Hello there. How are you today?"])
        #expect(player.played.count == 3)
        #expect(model.messages.last?.text == "Hello there. How are you today? Good")
        #expect(!model.isSpeaking)
    }

    @Test("The first sentence is fetched before the rest of the reply has arrived")
    func speaksBeforeReplyEnds() async {
        let api = speaking([voicePage(Self.catalogue), audio, audio])
        var requestsMidReply = 0
        let stub = StreamingConversation(pieces: ["First one. Sec", "ond one."])
        model.makeSiriConversation = { [player] _, _ in
            Gate(stub) { requestsMidReply = api.requests.count; _ = player }
        }
        model.llmProvider = .siri
        await model.send("Hi")
        await model.speechTask?.value
        // The voices and the first sentence's audio, asked for while the second was unfinished.
        #expect(requestsMidReply == 2)
        #expect(api.bodies.dropFirst().map { $0["text"] } == ["First one.", "Second one."])
    }

    @Test("A voice or speed changed part-way through a reply is used for the sentences that follow")
    func settingsChangeMidReply() async {
        let api = speaking([voicePage(Self.catalogue), audio, audio])
        let stub = StreamingConversation(pieces: ["Switching now. ", "How is this?"])
        model.makeSiriConversation = { [model] _, _ in
            Gate(stub) {
                model.voice = Voice(id: "id-bella", name: "Bella")
                model.speed = 2.0
            }
        }
        model.llmProvider = .siri
        await model.send("Change voice")
        await model.speechTask?.value
        #expect(api.requests.dropFirst().map { $0.url?.path } == [
            "/v1/text-to-speech/id-rachel/stream", "/v1/text-to-speech/id-bella/stream",
        ])
        #expect(player.played.map(\.rate) == [1.0, 2.0 / 1.2])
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

    @Test("A reply counts as being spoken until it finishes, and its sound drives the animation")
    func speakingState() async {
        _ = speaking([voicePage(Self.catalogue), audio])
        var loud = [Float](repeating: 0, count: Spectrum.bandCount)
        loud[1] = 0.01
        player.bands = loud
        var during: (speaking: Bool, spectrum: [Float]?) = (false, nil)
        player.whilePlaying = { [model] in during = (model.isSpeaking, model.speechSpectrum) }

        model.speak("Hello.")
        #expect(model.isSpeaking)  // from the moment the audio is asked for
        #expect(model.speechSpectrum == nil)
        await model.speechTask?.value

        #expect(during.speaking)
        #expect((during.spectrum?[1] ?? 0) > 0.5)
        #expect(during.spectrum?[2] == 0)
        #expect(!model.isSpeaking)
        #expect(model.speechSpectrum == nil)
    }

    @Test("Stopping ends the speaking state at once")
    func stops() async {
        _ = speaking([voicePage(Self.catalogue), audio])
        player.bands = [Float](repeating: 0.01, count: Spectrum.bandCount)
        player.whilePlaying = { [model] in
            model.stopSpeaking()
            #expect(!model.isSpeaking)
            #expect(model.speechSpectrum == nil)
        }
        model.speak("Hello.")
        let task = model.speechTask
        await task?.value
        #expect(player.stops > 0)
        #expect(!model.isSpeaking)
        #expect(model.messages.isEmpty)
    }

    @Test("A stopped reply finishing late does not end the one that replaced it")
    func replaced() async {
        _ = speaking([voicePage(Self.catalogue), audio, audio])
        await model.loadVoices()
        model.speak("One.")
        let first = model.speechTask
        var whenFirstEnded: Bool?
        player.whilePlaying = { [model] in
            await first?.value
            whenFirstEnded = model.isSpeaking
        }
        model.speak("Two.")
        await model.speechTask?.value
        #expect(whenFirstEnded == true)
        #expect(!model.isSpeaking)
        #expect(player.played.count == 1)
        // Being stopped is not a failure to report.
        #expect(model.messages.isEmpty)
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

/// Passes a reply through piece by piece, pausing after the first piece until the speech it
/// set off has been asked for, then running `between`.
@MainActor
private final class Gate: LLMConversation {
    let inner: StreamingConversation
    let between: () -> Void

    init(_ inner: StreamingConversation, between: @escaping () -> Void) {
        self.inner = inner
        self.between = between
    }

    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        onText(inner.pieces[0])
        // Let the speech tasks run as far as they can.
        for _ in 0..<50 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
        between()
        inner.pieces.dropFirst().forEach(onText)
        return inner.pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@Suite("Splitting replies into sentences")
struct SentenceSplitterTests {
    private func sentences(_ pieces: [String]) -> [String] {
        var splitter = SentenceSplitter()
        return pieces.flatMap { splitter.append($0) } + [splitter.finish()].compactMap { $0 }
    }

    @Test("A sentence is given out once the space after its final mark has arrived")
    func incremental() {
        var splitter = SentenceSplitter()
        #expect(splitter.append("Hello the") == [])
        #expect(splitter.append("re.") == [])
        #expect(splitter.append(" How are you? I") == ["Hello there.", "How are you?"])
        #expect(splitter.append("'m fine") == [])
        #expect(splitter.finish() == "I'm fine")
        #expect(splitter.finish() == nil)
    }

    @Test("Numbers, titles and initials do not end a sentence", arguments: [
        "It is 3.5 metres long.", "Ask Dr. Smith about it.", "J. K. Rowling wrote it.", "Use e.g. the first one.",
    ])
    func notBoundaries(text: String) {
        #expect(sentences([text]) == [text])
        // The same when it arrives a character at a time.
        #expect(sentences(text.map(String.init)) == [text])
    }

    @Test("Closing quotes stay with their sentence, and lines and wide full stops end one")
    func otherBoundaries() {
        #expect(sentences(["He said \"stop!\" Then he left."]) == ["He said \"stop!\"", "Then he left."])
        #expect(sentences(["Really?! Yes... well.\nNext line"]) == ["Really?!", "Yes...", "well.", "Next line"])
        #expect(sentences(["こんにちは。元気ですか？はい"]) == ["こんにちは。", "元気ですか？", "はい"])
    }

    @Test("Pieces with nothing to say are dropped")
    func nothingToSay() {
        #expect(sentences(["  \n\n ", "... ", "— "]) == [])
    }
}

@Suite("Reading streams")
struct StreamReadingTests {
    @Test("Events are found however the stream is cut up, and other lines are skipped")
    func serverSentEvents() {
        let text = "event: a\ndata: {\"n\":1}\n\n: comment\r\ndata:{\"s\":\"é\"}\r\n\ndata: [DONE]\n\ndata: {\"n\":2}\n"
        for size in [1, 3, 1000] {
            var reader = ServerSentEvents()
            var events: [JSONValue] = []
            var rest = Data(text.utf8)[...]
            while !rest.isEmpty {
                events += reader.append(Data(rest.prefix(size)))
                rest = rest.dropFirst(size)
            }
            #expect(events == [["n": 1], ["s": "é"], ["n": 2]])
        }
    }

    @Test("Samples are read across pieces that end half-way through one")
    func samples() {
        var reader = SampleReader()
        #expect(reader.read(Data([0x01, 0x00, 0xFF])) == [1])
        #expect(reader.read(Data([0xFF])) == [-1])
        #expect(reader.read(Data()) == [])
        #expect(reader.read(Data([0x00, 0x80, 0xFF, 0x7F])) == [.min, .max])
    }

    @Test("Text from separate blocks is kept from running together")
    func replyText() {
        var reply = ReplyText()
        #expect(reply.append("One", startsBlock: true) == "One")
        #expect(reply.append(" moment.", startsBlock: false) == " moment.")
        #expect(reply.append("", startsBlock: true) == "")
        #expect(reply.append("Done", startsBlock: false) == " Done")
        #expect(reply.append(".", startsBlock: false) == ".")
        #expect(reply.append("\nBye. ", startsBlock: true) == "\nBye. ")
        #expect(reply.trimmed == "One moment. Done.\nBye.")
    }
}

@Suite("Speech waveform")
struct SpeechWaveformTests {
    /// A 16-bit mono WAV file holding a sine wave.
    private func wav(frequency: Double, seconds: Double, sampleRate: Int = 32_000) -> Data {
        let count = Int(seconds * Double(sampleRate))
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16))
        append(UInt16(1)); append(UInt16(1)); append(UInt32(sampleRate)); append(UInt32(sampleRate * 2))
        append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(count * 2))
        for index in 0..<count {
            append(Int16(16_000 * sin(2 * Double.pi * frequency * Double(index) / Double(sampleRate))))
        }
        return data
    }

    @Test("Decoded audio gives the bands being heard at a moment of playback")
    func decodes() throws {
        var reader = SampleReader()
        let samples = reader.read(try MP3.samples(from: wav(frequency: 3_000, seconds: 0.5)))
        // Half a second, resampled to the rate the player works at.
        #expect(abs(samples.count - 12_000) < 200)
        var waveform = SpeechWaveform(sampleRate: SpeechFormat.sampleRate)
        waveform.append(samples.map { Float($0) / 32768 })
        // Bands are 750 Hz wide at this sample rate, so 3 kHz is band 4.
        let bands = waveform.bands(at: 0.25)
        #expect(bands.count == Spectrum.bandCount)
        #expect(bands.indices.max { bands[$0] < bands[$1] } == 4)
    }

    @Test("Beyond the end of the audio there is silence")
    func pastTheEnd() {
        let waveform = SpeechWaveform(samples: [Float](repeating: 0.5, count: 2_000), sampleRate: 1_000)
        #expect(waveform.bands(at: 5).allSatisfy { $0 == 0 })
        #expect(waveform.bands(at: 1)[0] > 0)
    }

    @Test("Audio that cannot be read is an error")
    func unreadable() {
        #expect(throws: (any Error).self) { try MP3.samples(from: Data("mp3-bytes".utf8)) }
    }
}
