import Foundation
@testable import Talkative

/// Stands in for the network: records each request and plays back queued responses.
final class StubAPI: @unchecked Sendable {
    typealias Response = (status: Int, body: JSONValue)

    private let lock = NSLock()
    private var queue: [Response]
    private var recorded: [URLRequest] = []

    init(_ responses: [Response]) {
        queue = responses
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    /// The JSON body of each request, in order.
    var bodies: [JSONValue] {
        requests.map { (try? JSONDecoder().decode(JSONValue.self, from: $0.httpBody ?? Data())) ?? .null }
    }

    var transport: LLMTransport.Send {
        { [self] request in
            let next = lock.withLock {
                recorded.append(request)
                return queue.isEmpty ? (status: 500, body: JSONValue.null) : queue.removeFirst()
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!
            return (Data(next.body.jsonText.utf8), response)
        }
    }

    var client: ClaudeClient {
        ClaudeClient(apiKey: "test-key", transport: transport, retryDelays: [.zero, .zero])
    }

    var elevenLabsClient: ElevenLabsClient {
        ElevenLabsClient(apiKey: "test-key", transport: transport, retryDelays: [.zero, .zero])
    }

    var xAIClient: XAIClient {
        XAIClient(apiKey: "test-key", transport: transport, retryDelays: [.zero, .zero])
    }
}

// MARK: Claude response builders

func reply(_ content: [JSONValue], stop: String = "end_turn") -> StubAPI.Response {
    (200, ["id": "msg_1", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
           "content": .array(content), "stop_reason": .string(stop)])
}

func text(_ value: String) -> JSONValue { ["type": "text", "text": .string(value)] }

func failure(_ status: Int, _ type: String, _ message: String) -> StubAPI.Response {
    (status, ["type": "error", "error": ["type": .string(type), "message": .string(message)]])
}

// MARK: xAI response builders

func grok(_ output: [JSONValue], status: String = "completed") -> StubAPI.Response {
    (200, ["id": "resp_1", "object": "response", "model": "grok-4.7", "status": .string(status),
           "output": .array(output)])
}

func grokText(_ value: String) -> JSONValue {
    ["type": "message", "role": "assistant", "status": "completed",
     "content": [["type": "output_text", "text": .string(value), "annotations": []]]]
}

func grokCall(_ id: String, _ name: String, _ arguments: String) -> JSONValue {
    ["type": "function_call", "id": .string("fc_" + id), "call_id": .string(id), "name": .string(name),
     "arguments": .string(arguments)]
}

let grokReasoning: JSONValue = [
    "type": "reasoning", "id": "rs_1", "summary": [], "status": "completed", "encrypted_content": "opaque-blob",
]

// MARK: ElevenLabs response builders

func voicePage(_ voices: [(id: String, name: String)], next: String? = nil) -> StubAPI.Response {
    (200, [
        "voices": .array(voices.map { ["voice_id": .string($0.id), "name": .string($0.name), "category": "premade"] }),
        "has_more": .bool(next != nil), "total_count": .number(Double(voices.count)),
        "next_page_token": next.map(JSONValue.string) ?? .null,
    ])
}

/// What ElevenLabs returns for a transcription.
func scribe(_ text: String) -> StubAPI.Response {
    (200, ["language_code": "eng", "language_probability": 1, "text": .string(text), "words": []])
}

/// What xAI returns for its voice list.
func grokVoices(_ voices: [(id: String, name: String)]) -> StubAPI.Response {
    (200, ["voices": .array(voices.map {
        ["voice_id": .string($0.id), "name": .string($0.name), "language": "multilingual", "gender": "female"]
    })])
}

/// What xAI returns for a transcription.
func grokTranscript(_ text: String) -> StubAPI.Response {
    (200, ["text": .string(text), "language": "en", "duration": 1.5, "words": []])
}

/// A second of speech-like sound, for the model to transcribe.
let spoken = Utterance(samples: (0..<16_000).map { 0.3 * sin(Float($0) * 0.2) }, sampleRate: 16_000)

/// Stands in for synthesized audio; the stub player never decodes it.
let audio: StubAPI.Response = (200, "mp3-bytes")

/// Records what it is asked to play instead of making sound.
@MainActor
final class StubPlayer: SpeechPlaying {
    private(set) var played: [(audio: Data, rate: Double)] = []
    private(set) var stops = 0
    var failure: (any Error)?
    /// Band strengths reported once playback starts.
    var bands: [Float]?
    /// Called while the audio is playing, after any bands are reported.
    var whilePlaying: (@MainActor () async -> Void)?

    func play(_ audio: Data, rate: Double, meter: @escaping @MainActor ([Float]) -> Void) async throws {
        if let failure { throw failure }
        played.append((audio, rate))
        if let bands { meter(bands) }
        await whilePlaying?()
    }

    func stop() { stops += 1 }
}
