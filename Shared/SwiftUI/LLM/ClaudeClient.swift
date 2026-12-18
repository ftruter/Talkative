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
    var transport: LLMTransport.Send = LLMTransport.urlSession
    /// Waits before each retry of an overloaded or rate-limited request.
    var retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// One Messages API call. Returns the whole response object.
    func send(system: String, messages: [JSONValue], tools: [MCPTool]) async throws -> JSONValue {
        let request = makeRequest(system: system, messages: messages, tools: tools)
        let (data, response) = try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard response.statusCode == 200 else {
            throw ClaudeError.api(
                status: response.statusCode,
                type: body?["error"]?["type"]?.stringValue,
                message: body?["error"]?["message"]?.stringValue ?? "HTTP \(response.statusCode)")
        }
        guard let body, body["content"] != nil else { throw ClaudeError.invalidResponse }
        return body
    }

    func makeRequest(system: String, messages: [JSONValue], tools: [MCPTool]) -> URLRequest {
        let body: JSONValue = [
            "model": .string(Self.model),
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
