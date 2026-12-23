import Foundation

/// A conversation with Claude that can call the app's tools.
///
/// Holds the message history in the API's own format. Assistant turns are stored exactly as
/// received and history is only ever appended to: the API requires earlier turns, including
/// their thinking blocks, to come back unchanged.
@MainActor
final class ClaudeConversation: LLMConversation {
    static var system: String { VoicePrompt.system(assistant: "Claude", device: PlatformInfo.deviceType) }

    /// Tool calls can chain, but a spoken reply should not take this many rounds.
    static let maxToolRounds = 8

    private let client: ClaudeClient
    private let tools: MCPServer
    private(set) var history: [JSONValue]

    /// - Parameter transcript: what was said before this provider joined the conversation.
    init(client: ClaudeClient, tools: MCPServer, transcript: [TranscriptTurn] = []) {
        self.client = client
        self.tools = tools
        history = transcript.map { ["role": .string($0.speaker.rawValue), "content": .string($0.text)] }
    }

    /// Runs any tools Claude calls on the way. If the turn fails, the history is left as it was before.
    ///
    /// Everything Claude writes is part of the reply, including what it says before calling a
    /// tool: it has been shown and spoken by the time the tool call arrives.
    func reply(to text: String, onText: (String) -> Void) async throws -> String {
        let checkpoint = history.count
        do {
            history.append(["role": "user", "content": .string(text)])
            var reply = ReplyText()
            for _ in 0..<Self.maxToolRounds {
                let response = try await client.stream(system: Self.system, messages: history, tools: tools.tools) {
                    let piece = reply.append($0, startsBlock: $1)
                    if !piece.isEmpty { onText(piece) }
                }
                guard case .array(let received)? = response["content"] else { throw ClaudeError.invalidResponse }
                let stopReason = response["stop_reason"]?.stringValue

                if stopReason == "refusal" {
                    throw ClaudeError.refused(category: response["stop_details"]?["category"]?.stringValue)
                }
                let content = Self.echoable(received)
                history.append(["role": "assistant", "content": .array(content)])

                guard stopReason == "tool_use" else { return reply.trimmed }
                // Every tool call in the turn is answered in one user message.
                var results: [JSONValue] = []
                for call in content where call["type"] == "tool_use" {
                    results.append(await runTool(call))
                }
                history.append(["role": "user", "content": .array(results)])
            }
            throw ClaudeError.tooManyToolRounds
        } catch {
            history.removeSubrange(checkpoint...)
            throw error
        }
    }

    /// The blocks of an assistant turn that may be sent back. When a fallback model took over
    /// part-way through a streamed reply, a `fallback` block marks the hand-over, and the API
    /// does not accept the first model's thinking or tool calls from before it.
    static func echoable(_ content: [JSONValue]) -> [JSONValue] {
        guard let handover = content.lastIndex(where: { $0["type"] == "fallback" }) else { return content }
        let dropped: Set<String> = ["thinking", "redacted_thinking", "tool_use"]
        return content.enumerated()
            .filter { index, block in index > handover || !dropped.contains(block["type"]?.stringValue ?? "") }
            .map(\.element)
    }

    private func runTool(_ call: JSONValue) async -> JSONValue {
        let outcome = await tools.callTool(call["name"]?.stringValue ?? "", arguments: call["input"] ?? [:])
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
