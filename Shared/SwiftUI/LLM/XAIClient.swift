import Foundation

/// Why a request to xAI did not produce a reply. Descriptions are written for the conversation view.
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
            "xAI could not reply: \(message)"
        case .invalidResponse:
            "xAI sent a reply this app could not read."
        case .incomplete:
            "xAI stopped before finishing its reply."
        case .tooManyToolRounds:
            "xAI kept calling tools without finishing its reply."
        }
    }
}

/// Sends requests to xAI's Responses API over plain HTTPS.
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

    /// xAI's error bodies are not documented, so accept the common shapes.
    private static func errorMessage(in body: JSONValue?, status: Int) -> String {
        body?["error"]?["message"]?.stringValue
            ?? body?["error"]?.stringValue
            ?? body?["message"]?.stringValue
            ?? "HTTP \(status)"
    }
}
