import Foundation

/// How LLM clients reach the network. Tests substitute their own `Open`.
enum LLMTransport {
    /// A response body, in pieces as they arrive.
    typealias Body = AsyncThrowingStream<Data, any Error>
    /// Sends a request and returns once the response has started.
    typealias Open = @Sendable (URLRequest) async throws -> (Body, HTTPURLResponse)

    static let urlSession: Open = { request in
        try await StreamingSession.shared.open(request)
    }

    /// Rate limited, server error, or overloaded.
    static let retryableStatuses: Set<Int> = [429, 500, 502, 503, 529]

    /// Sends a request, waiting and retrying while the service reports it is busy. The body is
    /// still arriving when this returns.
    static func open(
        _ request: URLRequest, via transport: Open, retryDelays: [Duration]
    ) async throws -> (Body, HTTPURLResponse) {
        var attempt = 0
        while true {
            let (body, response) = try await transport(request)
            guard retryableStatuses.contains(response.statusCode), attempt < retryDelays.count else {
                return (body, response)
            }
            try await Task.sleep(for: retryDelays[attempt])
            attempt += 1
        }
    }

    /// Sends a request with the same retries and waits for the whole body.
    static func send(
        _ request: URLRequest, via transport: Open, retryDelays: [Duration]
    ) async throws -> (Data, HTTPURLResponse) {
        let (body, response) = try await open(request, via: transport, retryDelays: retryDelays)
        return (try await collect(body), response)
    }

    static func collect(_ body: Body) async throws -> Data {
        var data = Data()
        for try await chunk in body { data.append(chunk) }
        return data
    }
}

/// Hands out response bodies piece by piece. `URLSession.bytes` would do, but it delivers single
/// bytes; a delegate receives the pieces as the network delivers them.
private final class StreamingSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = StreamingSession()

    private struct Call {
        var head: CheckedContinuation<(LLMTransport.Body, HTTPURLResponse), any Error>?
        var body: LLMTransport.Body.Continuation?
    }

    private let lock = NSLock()
    private var calls: [Int: Call] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func open(_ request: URLRequest) async throws -> (LLMTransport.Body, HTTPURLResponse) {
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { calls[task.taskIdentifier] = Call(head: continuation) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            // Ends the task with an error, which `didCompleteWithError` reports.
            completionHandler(.cancel)
            return
        }
        let (body, feed) = LLMTransport.Body.makeStream()
        // Whoever stops reading the body stops the download.
        feed.onTermination = { _ in dataTask.cancel() }
        let head = lock.withLock {
            let head = calls[dataTask.taskIdentifier]?.head
            calls[dataTask.taskIdentifier] = Call(body: feed)
            return head
        }
        head?.resume(returning: (body, http))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { calls[dataTask.taskIdentifier]?.body }?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let call = lock.withLock { calls.removeValue(forKey: task.taskIdentifier) }
        call?.head?.resume(throwing: error ?? URLError(.badServerResponse))
        call?.body?.finish(throwing: error)
    }
}

/// Reads a server-sent event stream, giving the JSON carried by each `data:` line.
struct ServerSentEvents {
    private var buffer = Data()

    /// Adds a piece of the body and returns the events it completes.
    mutating func append(_ chunk: Data) -> [JSONValue] {
        buffer.append(chunk)
        var events: [JSONValue] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[..<newline], as: UTF8.self)
            buffer = Data(buffer[(newline + 1)...])
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if let event = try? JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8)) {
                events.append(event)
            }
        }
        return events
    }
}

/// The text of a reply as it builds up from pieces that arrive in separate blocks or between
/// tool calls, kept from running one block's last word into the next block's first.
struct ReplyText {
    private(set) var text = ""
    private var atBlockStart = false

    /// Adds a piece and returns what to show and speak for it.
    mutating func append(_ piece: String, startsBlock: Bool) -> String {
        if startsBlock { atBlockStart = true }
        guard !piece.isEmpty else { return "" }
        var piece = piece
        if atBlockStart, let last = text.last, !last.isWhitespace, piece.first?.isWhitespace == false {
            piece = " " + piece
        }
        atBlockStart = false
        text += piece
        return piece
    }

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A conversation with one LLM provider that can call the app's tools.
@MainActor
protocol LLMConversation: AnyObject {
    /// Sends what the user said and returns the whole reply.
    /// - Parameter onText: given the reply in pieces as they arrive, so it can be shown and
    ///   spoken before it is complete. A conversation that cannot stream never calls it.
    func reply(to text: String, onText: (String) -> Void) async throws -> String
}

extension LLMConversation {
    func reply(to text: String) async throws -> String {
        try await reply(to: text) { _ in }
    }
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
    /// - Parameters:
    ///   - label: the name the app shows on this assistant's replies, where it differs.
    ///   - device: what the user is talking on, as Apple names it ("MacBook Pro", "iPhone"), or
    ///     nil where the app cannot tell. The assistant is told to use that name and no other.
    static func system(assistant: String, label: String? = nil, device: String?) -> String {
        let deviceNote = if let device {
            "The user is talking to you on their \(device). Whenever you mention the device they "
                + "are using, call it their \(device), by that name, and never a phone, laptop, computer "
                + "or anything else you might guess."
        } else {
            "The app cannot tell what kind of device the user is talking to you on. If you must "
                + "mention it, call it the device, and do not guess or invent what it is."
        }
        return """
        You are \(assistant), the voice in Talkative, an app for trying out speech-to-text and \
        text-to-speech. \(deviceNote) The user speaks to you and hears your reply read aloud by a \
        synthetic voice, so write the way a person talks: plain sentences, no markdown, lists, \
        headings, emoji or symbols that would sound odd when spoken. Keep replies to a sentence or \
        two unless the user asks for more. Reply in the language the user is speaking.

        What you receive is a transcription and may contain recognition mistakes; if a message \
        makes no sense, ask the user to repeat it rather than guessing.

        Your tools read the microphone's noise levels and change the app's settings: the voice \
        and LLM providers, the voice, and the speaking speed. Use them when the user asks about \
        audio quality or asks for a change, then say briefly what you found or did. Other tools \
        look outside the app: the current date and time, where the user is, the weather and \
        the latest news. You have no other way of knowing any of these, so call the tool \
        whenever one comes up and answer only from what it returns, in the units it gives. If \
        a tool fails or reports an error, say plainly that you could not find out and why, and \
        stop there: never guess, estimate or make up a date, time, place, temperature or \
        headline, even if asked to. The user's location is personal: fetch it only when the \
        user asks something that needs it. The user can \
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
