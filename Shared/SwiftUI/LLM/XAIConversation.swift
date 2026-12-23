import Foundation

/// A conversation with xAI's Grok that can call the app's tools.
///
/// Holds the conversation as Responses API input items. Everything the model returns, including
/// its encrypted reasoning items, is stored exactly as received and sent back on the next
/// request, as the API requires.
@MainActor
final class XAIConversation: LLMConversation {
    static var system: String {
        VoicePrompt.system(assistant: "Grok", label: LLMProvider.xAI.name, device: PlatformInfo.deviceType)
    }

    /// Tool calls can chain, but a spoken reply should not take this many rounds.
    static let maxToolRounds = 8

    private let client: XAIClient
    private let tools: MCPServer
    private(set) var history: [JSONValue]

    /// - Parameter transcript: what was said before this provider joined the conversation.
    init(client: XAIClient, tools: MCPServer, transcript: [TranscriptTurn] = []) {
        self.client = client
        self.tools = tools
        history = transcript.map { ["role": .string($0.speaker.rawValue), "content": .string($0.text)] }
    }

    /// If the turn fails, the history is left as it was before.
    ///
    /// Everything the model writes is part of the reply, including what it says before calling
    /// a tool: it has been shown and spoken by the time the tool call arrives.
    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        let checkpoint = history.count
        do {
            history.append(["role": "user", "content": .string(text)])
            var reply = ReplyText()
            for _ in 0..<Self.maxToolRounds {
                let response = try await client.stream(system: Self.system, input: history, tools: tools.tools) {
                    let piece = reply.append($0, startsBlock: $1)
                    if !piece.isEmpty { onText(piece) }
                }
                guard let output = response["output"]?.arrayValue else { throw XAIError.invalidResponse }
                history += output

                let calls = output.filter { $0["type"] == "function_call" }
                guard !calls.isEmpty else {
                    if reply.trimmed.isEmpty, response["status"] == "incomplete" { throw XAIError.incomplete }
                    return reply.trimmed
                }
                for call in calls {
                    history.append(await runTool(call))
                }
            }
            throw XAIError.tooManyToolRounds
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    private func runTool(_ call: JSONValue) async -> JSONValue {
        // Arguments arrive as JSON text. Unreadable text becomes no arguments, which the tool
        // then rejects with a message the model can act on.
        let arguments = (call["arguments"]?.stringValue)
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } ?? [:]
        let outcome = await tools.callTool(call["name"]?.stringValue ?? "", arguments: arguments)
        var text = (outcome["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        if outcome["isError"] == true { text = "Error: " + text }
        return ["type": "function_call_output", "call_id": call["call_id"] ?? "", "output": .string(text)]
    }
}
