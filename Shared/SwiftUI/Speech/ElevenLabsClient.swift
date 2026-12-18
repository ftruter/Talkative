import Foundation

/// Why ElevenLabs did not produce speech or a transcription. Descriptions are written for the conversation view.
enum ElevenLabsError: Error, Equatable, LocalizedError {
    case missingKey
    case api(status: Int, code: String?, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingKey:
            "No ElevenLabs API key. Enter one under API keys in the controls."
        case .api(status: 401, _, _), .api(status: 403, _, _):
            "The ElevenLabs API key was rejected. Keys are short-lived: enter a new one under API keys in the controls."
        case .api(_, _, let message):
            "ElevenLabs reported an error: \(message)"
        case .invalidResponse:
            "ElevenLabs sent a reply this app could not read."
        }
    }
}

/// Lists voices, turns text into speech and speech into text with ElevenLabs, over plain HTTPS.
struct ElevenLabsClient: Sendable {
    /// The low-latency model, which suits conversation and honours the speed setting.
    static let model = "eleven_flash_v2_5"
    /// Uncompressed 16-bit mono samples, which can be played as they arrive without decoding.
    /// 24 kHz is the highest rate every ElevenLabs plan includes.
    static let outputFormat = "pcm_24000"
    static let baseURL = URL(string: "https://api.elevenlabs.io")!
    /// The speeds the model can produce itself. Anything outside is rejected.
    static let nativeSpeedRange = 0.7...1.2

    var apiKey: String
    var transport: LLMTransport.Open = LLMTransport.urlSession
    /// Waits before each retry of an overloaded or rate-limited request.
    var retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// Splits a speed into the part the model produces (which sounds most natural) and the part
    /// left for the player to make up by playing faster or slower.
    static func split(speed: Double) -> (native: Double, playback: Double) {
        let native = min(max(speed, nativeSpeedRange.lowerBound), nativeSpeedRange.upperBound)
        return (native, speed / native)
    }

    // MARK: Voices

    /// Every voice the account can use, in the order ElevenLabs lists them.
    func voices() async throws -> [Voice] {
        var found: [(id: String, name: String)] = []
        var pageToken: String?
        // Bounded in case the service never stops reporting more pages.
        for _ in 0..<20 {
            let body = try await json(makeVoicesRequest(pageToken: pageToken))
            guard let page = body["voices"]?.arrayValue else { throw ElevenLabsError.invalidResponse }
            for voice in page {
                if let id = voice["voice_id"]?.stringValue, let name = voice["name"]?.stringValue {
                    found.append((id, name))
                }
            }
            pageToken = body["next_page_token"]?.stringValue
            guard body["has_more"] == true, pageToken != nil else { break }
        }
        return Self.named(found)
    }

    /// ElevenLabs names voices like "Bella - Professional, Bright, Warm". The part before the dash
    /// is what a person would say, so use it wherever that is still unambiguous.
    static func named(_ voices: [(id: String, name: String)]) -> [Voice] {
        func short(_ name: String) -> String {
            name.components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces)
        }
        var uses: [String: Int] = [:]
        for voice in voices { uses[short(voice.name), default: 0] += 1 }
        return voices.map { voice in
            let name = short(voice.name)
            return Voice(id: voice.id, name: uses[name] == 1 && !name.isEmpty ? name : voice.name)
        }
    }

    func makeVoicesRequest(pageToken: String?) -> URLRequest {
        var components = URLComponents(url: Self.baseURL.appending(path: "v2/voices"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "page_size", value: "100")]
        if let pageToken {
            components.queryItems?.append(URLQueryItem(name: "next_page_token", value: pageToken))
        }
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 30
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        return request
    }

    // MARK: Speech

    /// Audio of `text` in the given voice, in pieces as ElevenLabs produces them.
    /// - Parameters:
    ///   - previousText: what was said just before, so the voice carries on naturally from it.
    ///   - speed: within `nativeSpeedRange`.
    func speech(text: String, previousText: String? = nil, voiceID: String, speed: Double) async throws -> LLMTransport.Body {
        let request = makeSpeechRequest(text: text, previousText: previousText, voiceID: voiceID, speed: speed)
        let (body, response) = try await LLMTransport.open(request, via: transport, retryDelays: retryDelays)
        guard response.statusCode == 200 else {
            throw Self.error(status: response.statusCode, body: try await LLMTransport.collect(body))
        }
        return body
    }

    func makeSpeechRequest(text: String, previousText: String? = nil, voiceID: String, speed: Double) -> URLRequest {
        var components = URLComponents(
            url: Self.baseURL.appending(path: "v1/text-to-speech").appending(path: voiceID).appending(path: "stream"),
            resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "output_format", value: Self.outputFormat)]
        var body: [String: JSONValue] = [
            "text": .string(text),
            "model_id": .string(Self.model),
            "voice_settings": ["speed": .number(speed)],
        ]
        if let previousText { body["previous_text"] = .string(previousText) }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(JSONValue.object(body).jsonText.utf8)
        return request
    }

    // MARK: Transcription

    static let transcriptionModel = "scribe_v2"

    /// What was said in a WAV recording, or an empty string if nothing was.
    func transcribe(wav: Data, language: STTLanguage) async throws -> String {
        let body = try await json(makeTranscriptionRequest(wav: wav, language: language))
        guard let text = body["text"]?.stringValue else { throw ElevenLabsError.invalidResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func makeTranscriptionRequest(wav: Data, language: STTLanguage) -> URLRequest {
        var form = MultipartForm()
        form.add("model_id", Self.transcriptionModel)
        // ElevenLabs takes the language without a region.
        form.add("language_code", language.languageCode)
        // Only the words are wanted: no "(laughter)", no timings.
        form.add("tag_audio_events", "false")
        form.add("timestamps_granularity", "none")
        form.add(file: "file", filename: "speech.wav", type: "audio/wav", data: wav)
        var request = URLRequest(url: Self.baseURL.appending(path: "v1/speech-to-text"))
        request.timeoutInterval = 60
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        form.apply(to: &request)
        return request
    }

    // MARK: Responses

    private func json(_ request: URLRequest) async throws -> JSONValue {
        let (data, response) = try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        guard response.statusCode == 200 else { throw Self.error(status: response.statusCode, body: data) }
        guard let body = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ElevenLabsError.invalidResponse
        }
        return body
    }

    /// Errors carry `detail`: an object with a message, a plain string, or a list of validation
    /// problems.
    private static func error(status: Int, body: Data) -> ElevenLabsError {
        let detail = (try? JSONDecoder().decode(JSONValue.self, from: body))?["detail"]
        let message = detail?["message"]?.stringValue
            ?? detail?.stringValue
            ?? detail?.arrayValue?.first?["msg"]?.stringValue
            ?? "HTTP \(status)"
        return .api(status: status, code: detail?["code"]?.stringValue, message: message)
    }
}
