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
    /// The reply being spoken, counted from when its audio is asked for.
    private var speechID: UUID?
    /// True while a reply is being spoken or its audio is on the way.
    var isSpeaking: Bool { speechID != nil }
    /// The audio being heard split into frequency bands, as `AudioMonitor.spectrum` is for the
    /// microphone. Nil unless a reply is playing.
    private(set) var speechSpectrum: [Float]?
    @ObservationIgnored private var smoothedSpeechBands = [Float](repeating: 0, count: Spectrum.bandCount)
    var llmProvider: LLMProvider = .claude
    var voice: Voice = VoiceProvider.elevenLabs.voices[0]
    var language: STTLanguage = .preferred
    /// Speaker speed multiplier, within `speedRange`.
    var speed = 1.0
    var messages: [Message] = []
    /// True while waiting for the LLM's reply.
    private(set) var isResponding = false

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

    /// Adds what the user said to the conversation, fetches the LLM's reply and speaks it.
    func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        stopSpeaking()
        messages.append(Message(role: .user, text: text))
        isResponding = true
        defer { isResponding = false }

        // Remember who was asked: a tool call may switch provider before the reply arrives.
        let provider = llmProvider
        do {
            let reply = try await conversation(with: provider).reply(to: text)
            messages.append(Message(role: .assistant, text: reply, author: provider.name))
            speak(reply)
        } catch {
            messages.append(Message(role: .notice, text: error.localizedDescription))
        }
    }

    // MARK: Voices and speech

    /// Client for ElevenLabs. Built from the bundled API key on first use; tests supply their own.
    @ObservationIgnored var elevenLabsClient: ElevenLabsClient?
    /// Plays spoken replies. Nil means replies are shown but not spoken.
    @ObservationIgnored var speechPlayer: (any SpeechPlaying)?
    /// The reply being fetched or spoken, if any.
    @ObservationIgnored private(set) var speechTask: Task<Void, Never>?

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
        stopSpeaking()
        // xAI's voices are not connected yet, so its replies are shown without sound.
        guard let speechPlayer, voiceProvider == .elevenLabs, !text.isEmpty else { return }
        let id = UUID()
        speechID = id
        speechTask = Task {
            // A reply that was stopped or replaced has already been cleared away.
            defer { if speechID == id { endSpeech() } }
            do {
                try await fetchElevenLabsVoices()
                let (native, playback) = ElevenLabsClient.split(speed: speed)
                let audio = try await elevenLabs().speech(text: text, voiceID: voice.id, speed: native)
                try Task.checkCancellation()
                try await speechPlayer.play(audio, rate: playback) { [weak self] bands in
                    guard let self, self.speechID == id else { return }
                    self.speechSpectrum = Spectrum.levels(from: bands, smoothed: &self.smoothedSpeechBands)
                }
            } catch is CancellationError {
            } catch {
                // A request cut short by stopping fails in its own way; that is not worth a notice.
                guard !Task.isCancelled else { return }
                messages.append(Message(role: .notice, text: error.localizedDescription))
            }
        }
    }

    /// Stops the reply being spoken, or about to be.
    func stopSpeaking() {
        speechTask?.cancel()
        speechTask = nil
        speechPlayer?.stop()
        endSpeech()
    }

    private func endSpeech() {
        speechID = nil
        speechSpectrum = nil
        smoothedSpeechBands = [Float](repeating: 0, count: Spectrum.bandCount)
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
