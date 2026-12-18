import Foundation

/// Why a request to Claude did not produce a reply. Descriptions are written for the conversation view.
enum ClaudeError: Error, Equatable, LocalizedError {
    case missingKey
    case api(status: Int, type: String?, message: String)
    case invalidResponse
    case refused(category: String?)
    case tooManyToolRounds

    var errorDescription: String? {
        switch self {
        case .missingKey:
            "No Anthropic API key. Enter one under API keys in the controls."
        case .api(status: 401, _, _):
            "The Anthropic API key was rejected. Keys are short-lived: enter a new one under API keys in the controls."
        case .api(_, _, let message):
            "Claude could not reply: \(message)"
        case .invalidResponse:
            "Claude sent a reply this app could not read."
        case .refused:
            "Claude declined to answer that."
        case .tooManyToolRounds:
            "Claude kept calling tools without finishing its reply."
        }
    }
}

/// Sends Messages API requests to Claude over plain HTTPS (there is no official Swift SDK).
struct ClaudeClient: Sendable {
    static let model = "claude-opus-5-5"
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    /// Lets the API hand a request that Claude's safety classifiers decline to a fallback model.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let maxTokens = 16000

    var apiKey: String
    var transport: LLMTransport.Open = LLMTransport.urlSession
    /// Waits before each retry of an overloaded or rate-limited request.
    var retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// One Messages API call, streamed. Returns the whole response object, as a call that was
    /// not streamed would have.
    /// - Parameter onText: given the reply's text as it arrives, and whether the piece starts a
    ///   new block of text.
    @MainActor
    func stream(
        system: String, messages: [JSONValue], tools: [MCPTool],
        onText: (_ text: String, _ startsBlock: Bool) -> Void
    ) async throws -> JSONValue {
        let request = makeRequest(system: system, messages: messages, tools: tools)
        let (body, response) = try await LLMTransport.open(request, via: transport, retryDelays: retryDelays)
        guard response.statusCode == 200 else {
            let error = (try? JSONDecoder().decode(JSONValue.self, from: await LLMTransport.collect(body)))?["error"]
            throw ClaudeError.api(
                status: response.statusCode,
                type: error?["type"]?.stringValue,
                message: error?["message"]?.stringValue ?? "HTTP \(response.statusCode)")
        }
        var message = ClaudeStreamedMessage()
        var events = ServerSentEvents()
        for try await chunk in body {
            for event in events.append(chunk) {
                if let text = try message.apply(event) { onText(text.text, text.startsBlock) }
            }
        }
        guard let whole = message.whole else { throw ClaudeError.invalidResponse }
        return whole
    }

    func makeRequest(system: String, messages: [JSONValue], tools: [MCPTool]) -> URLRequest {
        let body: JSONValue = [
            "model": .string(Self.model),
            "stream": true,
            "max_tokens": .number(Double(Self.maxTokens)),
            "system": .string(system),
            // Spoken replies are short; low effort keeps the wait down. (Thinking cannot be turned
            // off on this model; effort is the control.)
            "output_config": ["effort": "low"],
            "fallbacks": "default",
            // Cache the tools, system prompt and conversation so far between turns.
            "cache_control": ["type": "ephemeral"],
            "tools": .array(tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema]
            }),
            "messages": .array(messages),
        ]
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        request.httpBody = Data(body.jsonText.utf8)
        return request
    }
}

/// Rebuilds a message from the events of a streamed Messages API call.
struct ClaudeStreamedMessage {
    private var message: [String: JSONValue]?
    private var blocks: [Int: [String: JSONValue]] = [:]
    /// Tool arguments arrive as fragments of JSON text, by block.
    private var arguments: [Int: String] = [:]
    private var lastTextBlock: Int?
    private var isComplete = false

    /// The message, once its last event has arrived.
    var whole: JSONValue? {
        guard isComplete, var message else { return nil }
        message["content"] = .array(blocks.sorted { $0.key < $1.key }.map { .object($0.value) })
        return .object(message)
    }

    /// Takes one event. Returns any text of the reply it carried.
    mutating func apply(_ event: JSONValue) throws -> (text: String, startsBlock: Bool)? {
        let index = event["index"]?.numberValue.map(Int.init) ?? 0
        switch event["type"]?.stringValue {
        case "message_start":
            if case .object(let start)? = event["message"] { message = start }
        case "content_block_start":
            if case .object(let block)? = event["content_block"] { blocks[index] = block }
        case "content_block_delta":
            let delta = event["delta"]
            switch delta?["type"]?.stringValue {
            case "text_delta":
                let text = delta?["text"]?.stringValue ?? ""
                extend("text", ofBlock: index, with: text)
                defer { lastTextBlock = index }
                return (text, lastTextBlock != index)
            case "thinking_delta":
                extend("thinking", ofBlock: index, with: delta?["thinking"]?.stringValue ?? "")
            case "signature_delta":
                blocks[index]?["signature"] = delta?["signature"]
            case "input_json_delta":
                arguments[index, default: ""] += delta?["partial_json"]?.stringValue ?? ""
            default:
                break
            }
        case "content_block_stop":
            if let text = arguments.removeValue(forKey: index), !text.isEmpty {
                guard let input = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
                    throw ClaudeError.invalidResponse
                }
                blocks[index]?["input"] = input
            }
        case "message_delta":
            // Carries how the message ended: the stop reason and, for a refusal, its details.
            if case .object(let changes)? = event["delta"] {
                message?.merge(changes) { _, new in new }
            }
        case "message_stop":
            isComplete = true
        case "error":
            let type = event["error"]?["type"]?.stringValue
            throw ClaudeError.api(
                status: type == "overloaded_error" ? 529 : 500, type: type,
                message: event["error"]?["message"]?.stringValue ?? "The reply was cut short.")
        default:
            break
        }
        return nil
    }

    private mutating func extend(_ key: String, ofBlock index: Int, with text: String) {
        let extended = (blocks[index]?[key]?.stringValue ?? "") + text
        blocks[index]?[key] = .string(extended)
    }
}
