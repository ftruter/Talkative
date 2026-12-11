import Foundation

/// A conversation with Claude that can call the app's tools.
///
/// Holds the message history in the API's own format. Assistant turns are stored exactly as
/// received and history is only ever appended to: the API requires earlier turns, including
/// their thinking blocks, to come back unchanged.
@MainActor
final class ClaudeConversation {
    static let system = """
        You are the voice in Talkative, an app for trying out speech-to-text and text-to-speech. \
        The user speaks to you and hears your reply read aloud by a synthetic voice, so write the \
        way a person talks: plain sentences, no markdown, lists, headings, emoji or symbols that \
        would sound odd when spoken. Keep replies to a sentence or two unless the user asks for \
        more. Reply in the language the user is speaking.

        What you receive is a transcription and may contain recognition mistakes; if a message \
        makes no sense, ask the user to repeat it rather than guessing.

        Your tools read the microphone's noise levels and change the app's settings: the voice \
        and LLM providers, the voice, and the speaking speed. Use them when the user asks about \
        audio quality or asks for a change, then say briefly what you found or did.
        """

    /// Tool calls can chain, but a spoken reply should not take this many rounds.
    static let maxToolRounds = 8

    private let client: ClaudeClient
    private let tools: MCPServer
    private(set) var history: [JSONValue] = []

    init(client: ClaudeClient, tools: MCPServer) {
        self.client = client
        self.tools = tools
    }

    /// Sends what the user said and returns Claude's reply, running any tools it calls on the way.
    /// If the turn fails, the history is left as it was before.
    func reply(to text: String) async throws -> String {
        let checkpoint = history.count
        do {
            history.append(["role": "user", "content": .string(text)])
            var spoken: [String] = []
            for _ in 0..<Self.maxToolRounds {
                let response = try await client.send(system: Self.system, messages: history, tools: tools.tools)
                guard case .array(let content)? = response["content"] else { throw ClaudeError.invalidResponse }
                let stopReason = response["stop_reason"]?.stringValue

                if stopReason == "refusal" {
                    throw ClaudeError.refused(category: response["stop_details"]?["category"]?.stringValue)
                }
                history.append(["role": "assistant", "content": .array(content)])
                let text = content
                    .compactMap { $0["type"] == "text" ? $0["text"]?.stringValue : nil }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                guard stopReason == "tool_use" else {
                    // Text written alongside tool calls is Claude's working note, not the answer:
                    // speak it only if the final turn says nothing.
                    return (text.isEmpty ? spoken : text).joined(separator: " ")
                }
                spoken += text
                // Every tool call in the turn is answered in one user message.
                let results = content.filter { $0["type"] == "tool_use" }.map(runTool)
                history.append(["role": "user", "content": .array(results)])
            }
            throw ClaudeError.tooManyToolRounds
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    private func runTool(_ call: JSONValue) -> JSONValue {
        let outcome = tools.callTool(call["name"]?.stringValue ?? "", arguments: call["input"] ?? [:])
        var text = ""
        if case .array(let blocks)? = outcome["content"] {
            text = blocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }
        return [
            "type": "tool_result",
            "tool_use_id": call["id"] ?? "",
            "content": .string(text),
            "is_error": outcome["isError"] ?? false,
        ]
    }
}
