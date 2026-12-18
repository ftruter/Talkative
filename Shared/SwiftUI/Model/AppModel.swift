import Foundation
import Observation

/// Everything the interface shows and edits.
@MainActor
@Observable
final class AppModel {
    var voiceProvider: VoiceProvider = .elevenLabs {
        didSet {
            if !voices.contains(voice), let first = voices.first {
                voice = first
            }
        }
    }
    /// Voices fetched from each provider. Until a provider's list arrives its starter list is shown.
    private var catalog: [VoiceProvider: [Voice]] = [:]
    /// True while a reply is being spoken.
    private(set) var isSpeaking = false
    var llmProvider: LLMProvider = .claude
    var voice: Voice = VoiceProvider.elevenLabs.voices[0]
    var language: STTLanguage = .preferred
    /// Speaker speed multiplier, within `speedRange`.
    var speed = 1.0
    var messages: [Message] = []
    /// True from sending a message until the LLM's reply is complete.
    private(set) var isResponding = false
    /// True until the first words of the reply arrive.
    var isAwaitingReply: Bool { isResponding && messages.last?.role != .assistant }

    let audio = AudioMonitor()
    /// The tools an LLM can call to inspect and change this model (see README, "MCP tools").
    @ObservationIgnored private(set) lazy var mcp = MCPServer(model: self)

    static let speedRange = 0.5...2.0
    static let speedStep = 0.1

    /// The model as the app runs it: replies are spoken aloud. A plain `AppModel()` stays silent,
    /// which is what previews and tests want.
    static func live() -> AppModel {
        let model = AppModel()
        // Hosting unit tests launches the app; it must not reach the network or make sound then.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            model.speechPlayer = SpeechPlayer()
        }
        return model
    }

    init() {
        #if DEBUG
        // Launch with `-sampleConversation YES` to see the conversation populated.
        if UserDefaults.standard.bool(forKey: "sampleConversation") {
            messages = Self.sampleMessages
        }
        #endif
    }

    /// Clients for the LLM providers. Built from the bundled API keys on first use; tests supply
    /// their own.
    @ObservationIgnored var claudeClient: ClaudeClient?
    @ObservationIgnored var xAIClient: XAIClient?
    /// Builds the Siri conversation. Tests supply their own; otherwise Apple's model is used.
    @ObservationIgnored var makeSiriConversation: ((MCPServer, [TranscriptTurn]) throws -> any LLMConversation)?
    /// The provider currently holding the conversation, and its copy of it.
    @ObservationIgnored private var conversation: (provider: LLMProvider, session: any LLMConversation)?

    /// Adds what the user said to the conversation, then shows and speaks the LLM's reply as it
    /// arrives.
    func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        stopSpeaking()
        messages.append(Message(role: .user, text: text))
        isResponding = true
        defer { isResponding = false }

        // Remember who was asked: a tool call may switch provider before the reply arrives.
        let provider = llmProvider
        // Joins the conversation when its first words arrive.
        let reply = Message(role: .assistant, text: "", author: provider.name)
        var arrived = ""
        var sentences = SentenceSplitter()
        beginSpeaking()
        do {
            let whole = try await conversation(with: provider).reply(to: text) { piece in
                arrived += piece
                show(arrived, as: reply)
                sentences.append(piece).forEach(say)
            }
            show(whole, as: reply)
            // A provider that does not stream hands over everything here.
            if whole.hasPrefix(arrived) {
                sentences.append(String(whole.dropFirst(arrived.count))).forEach(say)
            }
            sentences.finish().map(say)
            sentenceFeed?.finish()
        } catch {
            // The turn did not happen as far as the provider is concerned, so take back what
            // was shown of it.
            stopSpeaking()
            messages.removeAll { $0.id == reply.id }
            messages.append(Message(role: .notice, text: error.localizedDescription))
        }
    }

    /// Sets the text of a reply, adding it to the conversation if it is not there yet.
    private func show(_ text: String, as reply: Message) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = messages.lastIndex(where: { $0.id == reply.id }) {
            messages[index].text = text
        } else {
            var reply = reply
            reply.text = text
            messages.append(reply)
        }
    }

    // MARK: Voices and speech

    /// Client for ElevenLabs. Built from the bundled API key on first use; tests supply their own.
    @ObservationIgnored var elevenLabsClient: ElevenLabsClient?
    /// Plays spoken replies. Nil means replies are shown but not spoken.
    @ObservationIgnored var speechPlayer: (any SpeechPlaying)?
    /// The reply being spoken, if any. Ends when the last of it has been heard.
    @ObservationIgnored private(set) var speechTask: Task<Void, Never>?
    /// Takes the sentences of the reply being spoken, in order, as they become known.
    @ObservationIgnored private var sentenceFeed: AsyncStream<String>.Continuation?

    /// The voices the current voice provider offers.
    var voices: [Voice] { voices(for: voiceProvider) }

    func voices(for provider: VoiceProvider) -> [Voice] {
        catalog[provider] ?? provider.voices
    }

    /// Fetches the providers' real voices. Does nothing when speech is off; failures are left for
    /// `speak` to report, so a missing key does not greet the user with an error.
    func loadVoices() async {
        guard speechPlayer != nil else { return }
        try? await fetchElevenLabsVoices()
    }

    private func fetchElevenLabsVoices() async throws {
        guard catalog[.elevenLabs] == nil else { return }
        let fetched = try await elevenLabs().voices()
        guard !fetched.isEmpty, catalog[.elevenLabs] == nil else { return }
        catalog[.elevenLabs] = fetched
        if voiceProvider == .elevenLabs {
            // Keep the selection if the real list has a voice of the same name.
            voice = fetched.first { $0.name == voice.name } ?? fetched[0]
        }
    }

    private func elevenLabs() throws -> ElevenLabsClient {
        if elevenLabsClient == nil, let key = Secrets.load().elevenLabs {
            elevenLabsClient = ElevenLabsClient(apiKey: key)
        }
        guard let elevenLabsClient else { throw ElevenLabsError.missingKey }
        return elevenLabsClient
    }

    /// Speaks `text` in the selected voice at the selected speed, replacing anything being spoken.
    func speak(_ text: String) {
        beginSpeaking()
        var sentences = SentenceSplitter()
        sentences.append(text).forEach(say)
        sentences.finish().map(say)
        sentenceFeed?.finish()
    }

    /// Gets ready to speak a reply whose sentences will follow through `say`, replacing
    /// anything being spoken.
    private func beginSpeaking() {
        stopSpeaking()
        guard let speechPlayer else { return }
        let (sentences, feed) = AsyncStream<String>.makeStream()
        sentenceFeed = feed
        speechTask = Task { await speak(sentences, through: speechPlayer) }
    }

    private func say(_ sentence: String) {
        sentenceFeed?.yield(sentence)
    }

    /// Plays each sentence's audio in turn. The audio is fetched by a second task, so the next
    /// sentence is already arriving while this one is heard.
    private func speak(_ sentences: AsyncStream<String>, through player: any SpeechPlaying) async {
        let (clips, queue) = AsyncStream<(audio: LLMTransport.Body, rate: Double)>.makeStream()
        let fetching = Task {
            defer { queue.finish() }
            try await synthesize(sentences) { queue.yield(($0, $1)) }
        }
        await withTaskCancellationHandler {
            do {
                for await clip in clips {
                    isSpeaking = true
                    try await player.play(clip.audio, rate: clip.rate)
                }
                try await fetching.value
            } catch {
                fetching.cancel()
                if !Task.isCancelled {
                    messages.append(Message(role: .notice, text: error.localizedDescription))
                }
            }
            isSpeaking = false
        } onCancel: {
            fetching.cancel()
        }
    }

    /// Asks ElevenLabs for each sentence's audio, one request at a time, handing each on as
    /// soon as it starts to arrive. The voice and speed are read afresh for every sentence, so
    /// a change made by a tool half-way through a reply is heard in the rest of it.
    private func synthesize(
        _ sentences: AsyncStream<String>, onClip: (_ audio: LLMTransport.Body, _ rate: Double) -> Void
    ) async throws {
        var said = ""
        for await sentence in sentences {
            // xAI's voices are not connected yet, so its replies are shown without sound.
            guard voiceProvider == .elevenLabs else { continue }
            try await fetchElevenLabsVoices()
            let (native, playback) = ElevenLabsClient.split(speed: speed)
            let audio = try await elevenLabs().speech(
                text: sentence, previousText: said.isEmpty ? nil : String(said.suffix(300)),
                voiceID: voice.id, speed: native)
            said += (said.isEmpty ? "" : " ") + sentence

            let (clip, feed) = LLMTransport.Body.makeStream()
            onClip(clip, playback)
            do {
                for try await chunk in audio { feed.yield(chunk) }
                feed.finish()
            } catch {
                feed.finish(throwing: error)
                throw error
            }
        }
    }

    func stopSpeaking() {
        sentenceFeed?.finish()
        sentenceFeed = nil
        speechTask?.cancel()
        speechTask = nil
        speechPlayer?.stop()
    }

    /// The conversation with `provider`.
    ///
    /// A provider that was not the last to reply starts from the visible conversation so far, so
    /// switching provider does not lose the thread.
    private func conversation(with provider: LLMProvider) throws -> any LLMConversation {
        if let conversation, conversation.provider == provider { return conversation.session }
        // Everything before the message being sent now.
        let transcript = TranscriptTurn.turns(from: Array(messages.dropLast()))
        let session: any LLMConversation
        switch provider {
        case .claude:
            if claudeClient == nil, let key = Secrets.load().anthropic {
                claudeClient = ClaudeClient(apiKey: key)
            }
            guard let claudeClient else { throw ClaudeError.missingKey }
            session = ClaudeConversation(client: claudeClient, tools: mcp, transcript: transcript)
        case .xAI:
            if xAIClient == nil, let key = Secrets.load().xAI {
                xAIClient = XAIClient(apiKey: key)
            }
            guard let xAIClient else { throw XAIError.missingKey }
            session = XAIConversation(client: xAIClient, tools: mcp, transcript: transcript)
        case .siri:
            session = try (makeSiriConversation ?? Siri.conversation)(mcp, transcript)
        }
        conversation = (provider, session)
        return session
    }

    func toggleListening() {
        if audio.isRunning {
            audio.stop()
        } else {
            Task { await audio.start() }
        }
    }
}

#if DEBUG
extension AppModel {
    static let sampleMessages: [Message] = [
        Message(role: .user, text: "Can you hear me okay?"),
        Message(role: .assistant, text: "Loud and clear. The background is fairly quiet, so transcription should be accurate.", author: "Claude"),
        Message(role: .user, text: "Switch to a different voice and speak a little faster."),
        Message(role: .assistant, text: "Done. How does this sound?", author: "Claude"),
        Message(role: .user, text: "Better. What's the average noise level over the last minute?"),
        Message(role: .assistant, text: "About minus 52 decibels, with a signal-to-noise ratio near 30.", author: "Claude"),
    ]

    static var sample: AppModel {
        let model = AppModel()
        model.messages = sampleMessages
        return model
    }
}
#endif
