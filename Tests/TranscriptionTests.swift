import Foundation
import Testing
@testable import Talkative

@Suite("Utterance detection")
struct UtteranceDetectorTests {
    static let rate = 16_000.0
    static let quiet: Float = 1e-7   // -70 dB
    static let loud: Float = 1e-2    // -20 dB

    /// Feeds `seconds` of sound at one power in 20 ms buffers; returns the utterances completed.
    @discardableResult
    private func feed(_ detector: inout UtteranceDetector, _ power: Float, seconds: Double) -> [Utterance] {
        let buffer = [Float](repeating: power.squareRoot(), count: 320)
        return (0..<Int((seconds / 0.02).rounded())).compactMap { _ in
            detector.ingest(samples: buffer, power: power, sampleRate: Self.rate)
        }
    }

    @Test("Speech followed by a pause comes out once, with a little quiet either side")
    func utterance() throws {
        var detector = UtteranceDetector()
        #expect(feed(&detector, Self.quiet, seconds: 1).isEmpty)
        #expect(feed(&detector, Self.loud, seconds: 1).isEmpty)
        #expect(detector.isHearingSpeech)
        let found = feed(&detector, Self.quiet, seconds: 1)
        let utterance = try #require(found.first)
        #expect(found.count == 1)
        #expect(!detector.isHearingSpeech)
        #expect(utterance.sampleRate == Self.rate)
        // 0.3 s before, 1 s of speech, 0.3 s after.
        #expect(abs(utterance.duration - 1.6) < 0.1)
        #expect(utterance.samples.first == Self.quiet.squareRoot())
        #expect(utterance.samples.last == Self.quiet.squareRoot())
    }

    @Test("Short pauses between words do not split an utterance")
    func shortPause() {
        var detector = UtteranceDetector()
        feed(&detector, Self.quiet, seconds: 0.5)
        feed(&detector, Self.loud, seconds: 0.5)
        #expect(feed(&detector, Self.quiet, seconds: 0.5).isEmpty)
        #expect(feed(&detector, Self.loud, seconds: 0.5).isEmpty)
        #expect(feed(&detector, Self.quiet, seconds: 1).count == 1)
    }

    @Test("Clicks and brief noises are ignored", arguments: [0.04, 0.2])
    func noise(seconds: Double) {
        var detector = UtteranceDetector()
        feed(&detector, Self.quiet, seconds: 0.5)
        feed(&detector, Self.loud, seconds: seconds)
        #expect(feed(&detector, Self.quiet, seconds: 2).isEmpty)
        #expect(!detector.isHearingSpeech)
    }

    @Test("Finishing early returns the speech so far; discarding drops it")
    func finishAndDiscard() {
        var detector = UtteranceDetector()
        feed(&detector, Self.quiet, seconds: 0.5)
        feed(&detector, Self.loud, seconds: 1)
        #expect((detector.finish()?.duration ?? 0) > 1)
        #expect(detector.finish() == nil)

        feed(&detector, Self.quiet, seconds: 0.5)
        feed(&detector, Self.loud, seconds: 1)
        detector.discard()
        #expect(detector.finish() == nil)
    }

    @Test("Steady noise becomes the background instead of endless speech")
    func steadyNoise() {
        var detector = UtteranceDetector()
        feed(&detector, Self.quiet, seconds: 1)
        // -35 dB, from a fan say: speech-like at first, then recognised as the room.
        let found = feed(&detector, 10 ** -3.5, seconds: 60)
        #expect(found.count == 1)
        #expect((found.first?.duration ?? 99) < 30)
        #expect(!detector.isHearingSpeech)
        // Speech over the noise is still heard.
        feed(&detector, Self.loud, seconds: 1)
        #expect(detector.isHearingSpeech)
    }

    @Test("Speech that never pauses is cut at the maximum length")
    func maximumLength() {
        var detector = UtteranceDetector()
        feed(&detector, Self.quiet, seconds: 1)
        // Alternating loud and quiet keeps the background low, as real speech does.
        var found: [Utterance] = []
        for _ in 0..<80 {
            found += feed(&detector, Self.loud, seconds: 0.4)
            found += feed(&detector, Self.quiet, seconds: 0.1)
        }
        #expect(found.count == 1)
        #expect(abs((found.first?.duration ?? 0) - 30) < 0.1)
    }

    @Test("Empty buffers and a missing sample rate are ignored")
    func empty() {
        var detector = UtteranceDetector()
        #expect(detector.ingest(samples: [], power: 1, sampleRate: Self.rate) == nil)
        #expect(detector.ingest(samples: [1, 1], power: 1, sampleRate: 0) == nil)
        #expect(!detector.isHearingSpeech)
    }
}

private func ** (base: Float, exponent: Float) -> Float { pow(base, exponent) }
infix operator **: MultiplicationPrecedence

@Suite("WAV encoding")
struct WAVTests {
    private func tone(rate: Double, seconds: Double = 1) -> Utterance {
        Utterance(
            samples: (0..<Int(rate * seconds)).map { 0.5 * sin(2 * .pi * 440 * Float($0) / Float(rate)) },
            sampleRate: rate)
    }

    private func integer<T: FixedWidthInteger>(_ type: T.Type, in data: Data, at offset: Int) -> T {
        data.subdata(in: offset..<offset + MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
    }

    @Test("Microphone audio becomes a 16 kHz, 16-bit, one-channel WAV file", arguments: [48_000.0, 44_100.0, 16_000.0])
    func encode(rate: Double) throws {
        let data = try #require(WAV.encode(tone(rate: rate)))
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<16], as: UTF8.self) == "WAVEfmt ")
        #expect(integer(UInt16.self, in: data, at: 20) == 1)        // PCM
        #expect(integer(UInt16.self, in: data, at: 22) == 1)        // channels
        #expect(integer(UInt32.self, in: data, at: 24) == 16_000)
        #expect(integer(UInt32.self, in: data, at: 28) == 32_000)
        #expect(integer(UInt16.self, in: data, at: 34) == 16)
        #expect(String(decoding: data[36..<40], as: UTF8.self) == "data")
        let byteCount = Int(integer(UInt32.self, in: data, at: 40))
        #expect(data.count == 44 + byteCount)
        #expect(Int(integer(UInt32.self, in: data, at: 4)) == 36 + byteCount)
        // A second of sound, give or take the resampler's edges.
        #expect(abs(byteCount - 32_000) < 1_000)
    }

    @Test("Resampling keeps the loudness")
    func loudness() throws {
        let samples = try #require(WAV.resample(tone(rate: 48_000)))
        let peak = try #require(samples.map { abs(Int($0)) }.max())
        #expect(abs(peak - 16_384) < 1_000)
    }

    @Test("Nothing to encode gives nothing")
    func empty() {
        #expect(WAV.encode(Utterance(samples: [], sampleRate: 48_000)) == nil)
    }
}

@Suite("Transcription requests")
struct TranscriptionRequestTests {
    private let wav = Data("RIFF-wav-bytes".utf8)

    private func body(_ request: URLRequest) -> String {
        String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }

    @Test("A form lists its fields between boundaries and closes with one")
    func form() {
        var form = MultipartForm(boundary: "B")
        form.add("language", "en")
        form.add(file: "file", filename: "speech.wav", type: "audio/wav", data: Data("abc".utf8))
        var request = URLRequest(url: URL(string: "https://example.com")!)
        form.apply(to: &request)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(body(request) == """
            --B\r\nContent-Disposition: form-data; name="language"\r\n\r\nen\r\n\
            --B\r\nContent-Disposition: form-data; name="file"; filename="speech.wav"\r\n\
            Content-Type: audio/wav\r\n\r\nabc\r\n--B--\r\n
            """)
    }

    @Test("An ElevenLabs request names the model and language and carries the recording")
    func elevenLabsRequest() throws {
        let request = ElevenLabsClient(apiKey: "test-key").makeTranscriptionRequest(wav: wav, language: STTLanguage(id: "en-GB"))
        #expect(request.url?.absoluteString == "https://api.elevenlabs.io/v1/speech-to-text")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "xi-api-key") == "test-key")
        #expect(try #require(request.value(forHTTPHeaderField: "Content-Type")).hasPrefix("multipart/form-data; boundary="))
        let body = body(request)
        #expect(body.contains("name=\"model_id\"\r\n\r\nscribe_v2\r\n"))
        #expect(body.contains("name=\"language_code\"\r\n\r\nen\r\n"))
        #expect(body.contains("name=\"tag_audio_events\"\r\n\r\nfalse\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF-wav-bytes\r\n"))
    }

    @Test("An xAI request carries the language, then the recording as the last field")
    func xAIRequest() throws {
        let request = XAIClient(apiKey: "test-key").makeTranscriptionRequest(wav: wav, language: STTLanguage(id: "fr-FR"))
        #expect(request.url?.absoluteString == "https://api.x.ai/v1/stt")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        let body = body(request)
        let language = try #require(body.range(of: "name=\"language\"\r\n\r\nfr\r\n"))
        let file = try #require(body.range(of: "name=\"file\"; filename=\"speech.wav\""))
        #expect(language.upperBound <= file.lowerBound)
        #expect(body.hasSuffix("RIFF-wav-bytes\r\n--\(try #require(request.value(forHTTPHeaderField: "Content-Type")).dropFirst(30))--\r\n"))
    }

    @Test("xAI gets a region only for Spanish and Portuguese", arguments: [
        ("en-US", "en"), ("en-ZA", "en"), ("es-MX", "es-MX"), ("es-ES", "es-ES"), ("pt-BR", "pt-BR"),
        ("zh-CN", "zh"), ("ar-SA", "ar"),
    ])
    func xAILanguage(tag: String, expected: String) {
        #expect(XAIClient.transcriptionLanguage(for: STTLanguage(id: tag)) == expected)
    }

    @Test("Transcriptions come back as trimmed text")
    func text() async throws {
        let language = STTLanguage(id: "en-US")
        #expect(try await StubAPI([scribe(" Hello there. ")]).elevenLabsClient.transcribe(wav: wav, language: language) == "Hello there.")
        #expect(try await StubAPI([grokTranscript("Hello there.\n")]).xAIClient.transcribe(wav: wav, language: language) == "Hello there.")
    }

    @Test("Failures carry the service's own message")
    func failures() async {
        let language = STTLanguage(id: "en-US")
        let elevenLabs = StubAPI([(400, ["detail": ["code": "invalid_parameters", "message": "Invalid language code"]])])
        await #expect(throws: ElevenLabsError.api(status: 400, code: "invalid_parameters", message: "Invalid language code")) {
            try await elevenLabs.elevenLabsClient.transcribe(wav: wav, language: language)
        }
        let xAI = StubAPI([(400, ["code": "Client specified an invalid argument", "error": "Incorrect API key provided."])])
        await #expect(throws: XAIError.api(status: 400, message: "Incorrect API key provided.")) {
            try await xAI.xAIClient.transcribe(wav: wav, language: language)
        }
        await #expect(throws: ElevenLabsError.invalidResponse) {
            try await StubAPI([(200, ["words": []])]).elevenLabsClient.transcribe(wav: wav, language: language)
        }
        await #expect(throws: XAIError.invalidResponse) {
            try await StubAPI([(200, ["words": []])]).xAIClient.transcribe(wav: wav, language: language)
        }
    }
}

@Suite("Hearing the user")
@MainActor
struct HearingTests {
    private func model(_ api: StubAPI) -> AppModel {
        let model = AppModel()
        model.claudeClient = api.client
        model.elevenLabsClient = api.elevenLabsClient
        model.xAIClient = api.xAIClient
        return model
    }

    @Test("What the user says is transcribed by ElevenLabs and answered")
    func elevenLabs() async throws {
        let api = StubAPI([scribe("Can you hear me?"), reply([text("Loud and clear.")])])
        let model = model(api)
        model.language = STTLanguage(id: "en-GB")
        await model.hear(spoken)
        #expect(model.messages.map(\.text) == ["Can you hear me?", "Loud and clear."])
        #expect(model.messages.map(\.role) == [.user, .assistant])
        #expect(!model.isTranscribing)
        #expect(api.requests.map(\.url?.path) == ["/v1/speech-to-text", "/v1/messages"])
        let upload = String(decoding: try #require(api.requests[0].httpBody), as: UTF8.self)
        #expect(upload.contains("name=\"language_code\"\r\n\r\nen\r\n"))
        #expect(upload.contains("RIFF"))
    }

    @Test("With xAI as the voice provider, xAI transcribes")
    func xAI() async {
        let api = StubAPI([grokTranscript("Bonjour."), reply([text("Bonjour !")])])
        let model = model(api)
        model.voiceProvider = .xAI
        await model.hear(spoken)
        #expect(model.messages.map(\.text) == ["Bonjour.", "Bonjour !"])
        #expect(api.requests.map(\.url?.path) == ["/v1/stt", "/v1/messages"])
    }

    @Test("Sound with no words in it sends nothing")
    func noWords() async {
        let api = StubAPI([scribe("")])
        let model = model(api)
        await model.hear(spoken)
        #expect(model.messages.isEmpty)
        #expect(api.requests.count == 1)
    }

    @Test("A transcription failure is shown in the conversation")
    func failure() async {
        let api = StubAPI([(401, ["detail": ["code": "unauthorized", "message": "Invalid API key"]])])
        let model = model(api)
        await model.hear(spoken)
        #expect(model.messages.map(\.role) == [.notice])
        #expect(model.messages.last?.text.contains("ElevenLabs API key was rejected") == true)
        #expect(!model.isTranscribing)
        #expect(model.canHear)
    }

    @Test("The microphone's utterances reach the model while it can hear")
    func capture() {
        let audio = AudioMonitor()
        var heard: [Utterance] = []
        audio.onUtterance = { heard.append($0) }
        func feed(_ power: Float, seconds: Double, from start: Double) {
            let buffer = [Float](repeating: power.squareRoot(), count: 320)
            for index in 0..<Int((seconds / 0.02).rounded()) {
                audio.ingest(power: power, samples: buffer, sampleRate: 16_000, at: start + Double(index) * 0.02)
            }
        }
        feed(1e-7, seconds: 0.5, from: 0)
        feed(1e-2, seconds: 1, from: 0.5)
        feed(1e-7, seconds: 1, from: 1.5)
        #expect(heard.count == 1)

        // While the app is busy or talking, nothing is picked out.
        audio.shouldCapture = { false }
        feed(1e-2, seconds: 1, from: 2.5)
        feed(1e-7, seconds: 1, from: 3.5)
        #expect(heard.count == 1)
    }
}
