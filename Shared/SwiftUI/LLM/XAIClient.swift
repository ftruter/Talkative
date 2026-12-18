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
            "No xAI API key. Add one to .secrets.json and rebuild."
        case .api(status: 401, _), .api(status: 403, _):
            "The xAI API key was rejected. Keys are short-lived: update .secrets.json and rebuild."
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
    var transport: LLMTransport.Open = LLMTransport.urlSession
    /// Waits before each retry of an overloaded or rate-limited request.
    var retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    /// One Responses API call, streamed. `input` is the whole conversation; returns the whole
    /// response object, as a call that was not streamed would have.
    /// - Parameter onText: given the reply's text as it arrives, and whether the piece starts a
    ///   new block of text.
    @MainActor
    func stream(
        system: String, input: [JSONValue], tools: [MCPTool],
        onText: (_ text: String, _ startsBlock: Bool) -> Void
    ) async throws -> JSONValue {
        let request = makeRequest(system: system, input: input, tools: tools)
        let (body, response) = try await LLMTransport.open(request, via: transport, retryDelays: retryDelays)
        guard response.statusCode == 200 else {
            let error = try? JSONDecoder().decode(JSONValue.self, from: await LLMTransport.collect(body))
            throw XAIError.api(status: response.statusCode, message: Self.errorMessage(in: error, status: response.statusCode))
        }
        var whole: [String: JSONValue]?
        var items: [Int: JSONValue] = [:]
        var lastTextBlock: [JSONValue?] = []
        var events = ServerSentEvents()
        for try await chunk in body {
            for event in events.append(chunk) {
                switch event["type"]?.stringValue {
                case "response.output_text.delta":
                    let block = [event["output_index"], event["content_index"]]
                    onText(event["delta"]?.stringValue ?? "", block != lastTextBlock)
                    lastTextBlock = block
                case "response.output_item.done":
                    if let index = event["output_index"]?.numberValue, let item = event["item"] {
                        items[Int(index)] = item
                    }
                case "response.completed", "response.incomplete":
                    if case .object(let response)? = event["response"] { whole = response }
                case "response.failed", "error":
                    throw XAIError.api(status: 500, message: Self.errorMessage(in: event["response"] ?? event, status: 500))
                default:
                    break
                }
            }
        }
        guard var whole else { throw XAIError.invalidResponse }
        // The closing event is documented as carrying the complete response; if its items are
        // missing, use the ones that arrived one by one.
        if whole["output"]?.arrayValue == nil {
            guard !items.isEmpty else { throw XAIError.invalidResponse }
            whole["output"] = .array(items.sorted { $0.key < $1.key }.map(\.value))
        }
        return .object(whole)
    }

    func makeRequest(system: String, input: [JSONValue], tools: [MCPTool]) -> URLRequest {
        let body: JSONValue = [
            "model": .string(Self.model),
            "stream": true,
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
