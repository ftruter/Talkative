import Foundation

/// Why a request to xAI did not produce a reply, speech or a transcription. Descriptions are written for the conversation view.
enum XAIError: Error, Equatable, LocalizedError {
    case missingKey
    case api(status: Int, message: String)
    case invalidResponse
    case incomplete
    case tooManyToolRounds

    var errorDescription: String? {
        switch self {
        case .missingKey:
            "No xAI API key. Enter one under API keys in the controls."
        case .api(status: 401, _), .api(status: 403, _):
            "The xAI API key was rejected. Keys are short-lived: enter a new one under API keys in the controls."
        case .api(_, let message):
            "xAI reported an error: \(message)"
        case .invalidResponse:
            "xAI sent a reply this app could not read."
        case .incomplete:
            "xAI stopped before finishing its reply."
        case .tooManyToolRounds:
            "xAI kept calling tools without finishing its reply."
        }
    }
}

/// Sends requests to xAI's Responses, text-to-speech and speech-to-text APIs over plain HTTPS.
struct XAIClient: Sendable {
    static let model = "grok-4.7"
    static let endpoint = URL(string: "https://api.x.ai/v1/responses")!

    var apiKey: String
    var transport: LLMTransport.Send = LLMTransport.urlSession
    /// Waits before each retry of an overloaded or rate-limited request.
    var retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// One Responses API call. `input` is the whole conversation; returns the whole response object.
    func send(system: String, input: [JSONValue], tools: [MCPTool]) async throws -> JSONValue {
        let request = makeRequest(system: system, input: input, tools: tools)
        let (data, response) = try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard response.statusCode == 200 else {
            throw XAIError.api(status: response.statusCode, message: Self.errorMessage(in: body, status: response.statusCode))
        }
        guard let body, body["output"]?.arrayValue != nil else { throw XAIError.invalidResponse }
        return body
    }

    func makeRequest(system: String, input: [JSONValue], tools: [MCPTool]) -> URLRequest {
        let body: JSONValue = [
            "model": .string(Self.model),
            "input": .array([["role": "system", "content": .string(system)]] + input),
            // Spoken replies are short; low effort keeps the wait down. (Reasoning cannot be turned
            // off on this model.)
            "reasoning": ["effort": "low"],
            // The conversation is resent in full each turn, so xAI need not keep a copy. Resending
            // it requires the encrypted reasoning items to be returned.
            "store": false,
            "include": ["reasoning.encrypted_content"],
            "tools": .array(tools.map {
                ["type": "function", "name": .string($0.name), "description": .string($0.description),
                 "parameters": $0.inputSchema]
            }),
        ]
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(body.jsonText.utf8)
        return request
    }

    // MARK: Voices

    static let voicesEndpoint = URL(string: "https://api.x.ai/v1/tts/voices")!

    /// Every voice xAI offers, in the order it lists them (alphabetical, and all in one reply).
    func voices() async throws -> [Voice] {
        let (data, response) = try await LLMTransport.send(makeVoicesRequest(), via: transport, retryDelays: retryDelays)
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard response.statusCode == 200 else {
            throw XAIError.api(status: response.statusCode, message: Self.errorMessage(in: body, status: response.statusCode))
        }
        guard let listed = body?["voices"]?.arrayValue else { throw XAIError.invalidResponse }
        return listed.compactMap { voice in
            guard let id = voice["voice_id"]?.stringValue, let name = voice["name"]?.stringValue else { return nil }
            return Voice(id: id, name: name)
        }
    }

    func makeVoicesRequest() -> URLRequest {
        var request = URLRequest(url: Self.voicesEndpoint)
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: Speech

    static let speechEndpoint = URL(string: "https://api.x.ai/v1/tts")!
    /// The speeds xAI can produce itself. Anything outside is rejected.
    static let nativeSpeedRange = 0.7...1.5

    /// Splits a speed into the part xAI produces (which sounds most natural) and the part left
    /// for the player to make up by playing faster or slower.
    static func split(speed: Double) -> (native: Double, playback: Double) {
        let native = min(max(speed, nativeSpeedRange.lowerBound), nativeSpeedRange.upperBound)
        return (native, speed / native)
    }

    /// Audio of `text` in the given voice.
    /// - Parameter speed: within `nativeSpeedRange`.
    func speech(text: String, voiceID: String, speed: Double) async throws -> Data {
        let request = makeSpeechRequest(text: text, voiceID: voiceID, speed: speed)
        let (data, response) = try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        guard response.statusCode == 200 else {
            let body = try? JSONDecoder().decode(JSONValue.self, from: data)
            throw XAIError.api(status: response.statusCode, message: Self.errorMessage(in: body, status: response.statusCode))
        }
        guard !data.isEmpty else { throw XAIError.invalidResponse }
        return data
    }

    func makeSpeechRequest(text: String, voiceID: String, speed: Double) -> URLRequest {
        let body: JSONValue = [
            "text": .string(text),
            "voice_id": .string(voiceID),
            // Required. Replies follow the language the user speaks, so let xAI work it out.
            "language": "auto",
            "speed": .number(speed),
            // MP3, which every Apple platform plays.
            "output_format": ["codec": "mp3", "sample_rate": 44100, "bit_rate": 128_000],
        ]
        var request = URLRequest(url: Self.speechEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(body.jsonText.utf8)
        return request
    }

    // MARK: Transcription

    static let transcriptionEndpoint = URL(string: "https://api.x.ai/v1/stt")!

    /// What was said in a WAV recording, or an empty string if nothing was.
    func transcribe(wav: Data, language: STTLanguage) async throws -> String {
        let request = makeTranscriptionRequest(wav: wav, language: language)
        let (data, response) = try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard response.statusCode == 200 else {
            throw XAIError.api(status: response.statusCode, message: Self.errorMessage(in: body, status: response.statusCode))
        }
        guard let text = body?["text"]?.stringValue else { throw XAIError.invalidResponse }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func makeTranscriptionRequest(wav: Data, language: STTLanguage) -> URLRequest {
        var form = MultipartForm()
        form.add("language", Self.transcriptionLanguage(for: language))
        // xAI reads the options first: the file has to be the last field.
        form.add(file: "file", filename: "speech.wav", type: "audio/wav", data: wav)
        var request = URLRequest(url: Self.transcriptionEndpoint)
        request.timeoutInterval = 60
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        form.apply(to: &request)
        return request
    }

    /// xAI tells regions apart for Spanish and Portuguese only; other languages go without one.
    static func transcriptionLanguage(for language: STTLanguage) -> String {
        ["es", "pt"].contains(language.languageCode) ? language.id : language.languageCode
    }

    /// xAI's error bodies are not documented. The speech endpoints send `{"error": "…"}`; accept the
    /// other common shapes too.
    private static func errorMessage(in body: JSONValue?, status: Int) -> String {
        body?["error"]?["message"]?.stringValue
            ?? body?["error"]?.stringValue
            ?? body?["message"]?.stringValue
            ?? "HTTP \(status)"
    }
}
