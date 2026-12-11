import Foundation

/// How LLM clients reach the network. Tests substitute their own `Send`.
enum LLMTransport {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let urlSession: Send = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    /// Rate limited, server error, or overloaded.
    static let retryableStatuses: Set<Int> = [429, 500, 502, 503, 529]

    /// Sends a request, waiting and retrying while the service reports it is busy.
    static func send(
        _ request: URLRequest, via transport: Send, retryDelays: [Duration]
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            let (data, response) = try await transport(request)
            guard retryableStatuses.contains(response.statusCode), attempt < retryDelays.count else {
                return (data, response)
            }
            try await Task.sleep(for: retryDelays[attempt])
            attempt += 1
        }
    }
}

/// A conversation with one LLM provider that can call the app's tools.
@MainActor
protocol LLMConversation: AnyObject {
    /// Sends what the user said and returns the reply to speak.
    func reply(to text: String) async throws -> String
}

/// One side's contribution to the conversation so far, as plain text.
struct TranscriptTurn: Sendable, Equatable {
    enum Speaker: String, Sendable { case user, assistant }

    var speaker: Speaker
    var text: String

    /// The visible conversation as strictly alternating turns that end with the assistant, for
    /// handing to a provider that was not part of it. Notices are skipped, neighbouring messages
    /// from the same side are joined, and unanswered user messages at the end are dropped.
    static func turns(from messages: [Message]) -> [TranscriptTurn] {
        var turns: [TranscriptTurn] = []
        for message in messages {
            let speaker: Speaker
            switch message.role {
            case .user: speaker = .user
            case .assistant: speaker = .assistant
            case .notice: continue
            }
            if turns.last?.speaker == speaker {
                turns[turns.count - 1].text += "\n" + message.text
            } else {
                turns.append(TranscriptTurn(speaker: speaker, text: message.text))
            }
        }
        while turns.last?.speaker == .user { turns.removeLast() }
        while turns.first?.speaker == .assistant { turns.removeFirst() }
        return turns
    }
}

/// Instructions shared by every LLM provider.
enum VoicePrompt {
    static func system(assistant: String) -> String {
        """
        You are \(assistant), the voice in Talkative, an app for trying out speech-to-text and \
        text-to-speech. The user speaks to you and hears your reply read aloud by a synthetic \
        voice, so write the way a person talks: plain sentences, no markdown, lists, headings, \
        emoji or symbols that would sound odd when spoken. Keep replies to a sentence or two \
        unless the user asks for more. Reply in the language the user is speaking.

        What you receive is a transcription and may contain recognition mistakes; if a message \
        makes no sense, ask the user to repeat it rather than guessing.

        Your tools read the microphone's noise levels and change the app's settings: the voice \
        and LLM providers, the voice, and the speaking speed. Use them when the user asks about \
        audio quality or asks for a change, then say briefly what you found or did. The user can \
        switch between LLM providers, so earlier replies in this conversation may have come \
        from a different assistant. Its tool calls are not shown to you: take it at its word \
        about what it checked or changed, and do not repeat that work.
        """
    }
}
