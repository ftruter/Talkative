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

    /// Replies arrive the way the real services send them: Claude's and xAI's as server-sent
    /// events, cut into small pieces; everything else, errors included, as a plain body.
    var transport: LLMTransport.Open {
        { [self] request in
            let next = lock.withLock {
                recorded.append(request)
                return queue.isEmpty ? (status: 500, body: JSONValue.null) : queue.removeFirst()
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!
            var events: [JSONValue]?
            if next.status == 200, request.url?.host() == "api.anthropic.com", next.body["content"] != nil {
                events = claudeEvents(next.body)
            } else if next.status == 200, request.url?.host() == "api.x.ai", next.body["output"] != nil {
                events = grokEvents(next.body)
            }
            let data = events.map(serverSentEvents) ?? Data(next.body.jsonText.utf8)
            return (pieces(of: data, size: events == nil ? data.count : 16), response)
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
let audio: StubAPI.Response = (200, "audio-bytes")

/// Records what it is asked to play instead of making sound.
@MainActor
final class StubPlayer: SpeechPlaying {
    private(set) var played: [(audio: Data, rate: Double)] = []
    private(set) var formats: [SpeechFormat] = []
    private(set) var stops = 0
    private(set) var pauses = 0
    private(set) var resumes = 0
    var failure: (any Error)?
    /// Band strengths reported once playback starts.
    var bands: [Float]?
    /// Called while the audio is playing, after any bands are reported.
    var whilePlaying: (@MainActor () async -> Void)?

    func play(
        _ audio: LLMTransport.Body, format: SpeechFormat, rate: Double, meter: @escaping @MainActor ([Float]) -> Void
    ) async throws {
        if let failure { throw failure }
        played.append((try await LLMTransport.collect(audio), rate))
        formats.append(format)
        if let bands { meter(bands) }
        await whilePlaying?()
    }

    func pause() { pauses += 1 }

    func resume() { resumes += 1 }

    func stop() { stops += 1 }
}

// MARK: Streaming

/// A body that arrives in pieces of the given size.
func pieces(of data: Data, size: Int) -> LLMTransport.Body {
    LLMTransport.Body { continuation in
        var rest = data[...]
        while !rest.isEmpty {
            continuation.yield(Data(rest.prefix(max(size, 1))))
            rest = rest.dropFirst(max(size, 1))
        }
        continuation.finish()
    }
}

func serverSentEvents(_ events: [JSONValue]) -> Data {
    Data(events.map { "event: \($0["type"]?.stringValue ?? "")\ndata: \($0.jsonText)\n\n" }.joined().utf8)
}

/// Text in two parts, so that tests see it reassembled.
private func halves(_ text: String) -> [String] {
    let middle = text.index(text.startIndex, offsetBy: text.count / 2)
    return [String(text[..<middle]), String(text[middle...])].filter { !$0.isEmpty }
}

/// The events the Messages API streams for a message.
func claudeEvents(_ message: JSONValue) -> [JSONValue] {
    guard case .object(var start) = message else { return [] }
    start["content"] = []
    start["stop_reason"] = nil
    let stopDetails = start.removeValue(forKey: "stop_details")
    var events: [JSONValue] = [["type": "message_start", "message": .object(start)]]

    for (offset, block) in (message["content"]?.arrayValue ?? []).enumerated() {
        guard case .object(var opening) = block else { continue }
        let index = JSONValue.number(Double(offset))
        var deltas: [JSONValue] = []
        if let text = opening["text"]?.stringValue {
            opening["text"] = ""
            deltas += halves(text).map { ["type": "text_delta", "text": .string($0)] }
        }
        if let thinking = opening["thinking"]?.stringValue {
            opening["thinking"] = ""
            deltas += halves(thinking).map { ["type": "thinking_delta", "thinking": .string($0)] }
        }
        if let signature = opening.removeValue(forKey: "signature") {
            deltas.append(["type": "signature_delta", "signature": signature])
        }
        if opening["type"] == "tool_use", let input = opening["input"] {
            opening["input"] = [:]
            deltas += halves(input.jsonText).map { ["type": "input_json_delta", "partial_json": .string($0)] }
        }
        events.append(["type": "content_block_start", "index": index, "content_block": .object(opening)])
        events += deltas.map { ["type": "content_block_delta", "index": index, "delta": $0] }
        events.append(["type": "content_block_stop", "index": index])
    }

    var ending: [String: JSONValue] = ["stop_reason": message["stop_reason"] ?? nil]
    if let stopDetails { ending["stop_details"] = stopDetails }
    events.append(["type": "message_delta", "delta": .object(ending), "usage": ["output_tokens": 1]])
    events.append(["type": "message_stop"])
    return events
}

/// The events xAI's Responses API streams for a response.
func grokEvents(_ response: JSONValue) -> [JSONValue] {
    var events: [JSONValue] = [["type": "response.created"]]
    for (offset, item) in (response["output"]?.arrayValue ?? []).enumerated() {
        let index = JSONValue.number(Double(offset))
        for (part, block) in (item["content"]?.arrayValue ?? []).enumerated() where block["type"] == "output_text" {
            events += halves(block["text"]?.stringValue ?? "").map {
                ["type": "response.output_text.delta", "output_index": index,
                 "content_index": .number(Double(part)), "delta": .string($0)]
            }
        }
        events.append(["type": "response.output_item.done", "output_index": index, "item": item])
    }
    let ending = response["status"] == "incomplete" ? "response.incomplete" : "response.completed"
    events.append(["type": .string(ending), "response": response])
    return events
}
