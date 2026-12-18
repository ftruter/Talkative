import Foundation

/// A conversation with xAI's Grok that can call the app's tools.
///
/// Holds the conversation as Responses API input items. Everything the model returns, including
/// its encrypted reasoning items, is stored exactly as received and sent back on the next
/// request, as the API requires.
@MainActor
final class XAIConversation: LLMConversation {
    static let system = VoicePrompt.system(assistant: "Grok", label: LLMProvider.xAI.name)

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
    func reply(to text: String) async throws -> String {
        let checkpoint = history.count
        do {
            history.append(["role": "user", "content": .string(text)])
            var spoken: [String] = []
            for _ in 0..<Self.maxToolRounds {
                let response = try await client.send(system: Self.system, input: history, tools: tools.tools)
                guard let output = response["output"]?.arrayValue else { throw XAIError.invalidResponse }
                history += output

                let text = Self.spokenText(in: output)
                let calls = output.filter { $0["type"] == "function_call" }

                guard !calls.isEmpty else {
                    // Text written alongside tool calls is a working note, not the answer: speak
                    // it only if the final turn says nothing.
                    let reply = (text.isEmpty ? spoken : text).joined(separator: " ")
                    if reply.isEmpty, response["status"] == "incomplete" { throw XAIError.incomplete }
                    return reply
                }
                spoken += text
                history += calls.map(runTool)
            }
            throw XAIError.tooManyToolRounds
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    /// The text of every message item, skipping reasoning and tool calls.
    private static func spokenText(in output: [JSONValue]) -> [String] {
        var parts: [String] = []
        for item in output where item["type"] == "message" {
            for block in item["content"]?.arrayValue ?? [] where block["type"] == "output_text" {
                let text = (block["text"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { parts.append(text) }
            }
        }
        return parts
    }

    private func runTool(_ call: JSONValue) -> JSONValue {
        // Arguments arrive as JSON text. Unreadable text becomes no arguments, which the tool
        // then rejects with a message the model can act on.
        let arguments = (call["arguments"]?.stringValue)
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) } ?? [:]
        let outcome = tools.callTool(call["name"]?.stringValue ?? "", arguments: arguments)
        var text = (outcome["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        if outcome["isError"] == true { text = "Error: " + text }
        return ["type": "function_call_output", "call_id": call["call_id"] ?? "", "output": .string(text)]
    }
}
