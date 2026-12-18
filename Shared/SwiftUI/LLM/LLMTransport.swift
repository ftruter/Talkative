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
    ///
    /// Each user turn ends with a note naming who answered it (see `authorNote`). The note sits
    /// on the user's side because a model imitates the shape of earlier assistant turns: a name
    /// written there would turn up in its own spoken replies.
    static func turns(from messages: [Message]) -> [TranscriptTurn] {
        var turns: [TranscriptTurn] = []
        /// Who wrote each assistant turn, in step with `turns`.
        var authors: [[String]] = []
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
                authors.append([])
            }
            if let author = message.author, !authors[authors.count - 1].contains(author) {
                authors[authors.count - 1].append(author)
            }
        }
        while turns.last?.speaker == .user { turns.removeLast() }
        while turns.first?.speaker == .assistant {
            turns.removeFirst()
            authors.removeFirst()
        }
        // What is left is user, assistant, user, assistant…
        for index in stride(from: 0, to: turns.count - 1, by: 2) where !authors[index + 1].isEmpty {
            turns[index].text += "\n\n" + authorNote(authors[index + 1])
        }
        return turns
    }

    /// The note that tells a model which assistant answered the user turn it ends. The system
    /// prompts explain it, so keep its wording in step with them.
    static func authorNote(_ authors: [String]) -> String {
        "[App note, not said by the user: \(authors.formatted(.list(type: .and))) answered this.]"
    }
}

/// Instructions shared by every LLM provider.
enum VoicePrompt {
    /// - Parameter label: the name the app shows on this assistant's replies, where it differs.
    static func system(assistant: String, label: String? = nil) -> String {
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
        from a different assistant. Where that is possible, each earlier user message ends with \
        a bracketed app note naming the assistant that answered it; \(label ?? assistant) means \
        you, and a reply to a message with no note is yours. Never claim another assistant's \
        reply as your own. The notes are only for you: never read one out or write one \
        yourself. Another assistant's tool calls are not shown to you: take it at its word \
        about what it checked or changed, and do not repeat that work.
        """
    }
}
