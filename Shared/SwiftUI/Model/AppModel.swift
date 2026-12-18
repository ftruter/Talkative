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
            model.keys = KeychainKeys()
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

    // MARK: API keys

    /// Where API keys are kept. A plain `AppModel()` keeps them in memory; the running app uses the
    /// Keychain.
    @ObservationIgnored var keys: any APIKeyStoring = MemoryKeys() {
        didSet { providersWithKey = Self.providers(withKeyIn: keys) }
    }
    /// The providers a key is stored for. The keys themselves are never shown.
    private(set) var providersWithKey: Set<APIKeyProvider> = []

    private static func providers(withKeyIn keys: any APIKeyStoring) -> Set<APIKeyProvider> {
        Set(APIKeyProvider.allCases.filter { keys.key(for: $0) != nil })
    }

    /// Stores the key the user entered for `provider`, or removes the stored one if `key` is blank.
    /// The next request to that provider uses it.
    func setKey(_ key: String, for provider: APIKeyProvider) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try keys.setKey(key.isEmpty ? nil : key, for: provider)
        providersWithKey = Self.providers(withKeyIn: keys)
        // Drop whatever was built with the old key. A dropped conversation restarts from the
        // visible messages, so the thread is kept.
        switch provider {
        case .elevenLabs:
            elevenLabsClient = nil
            // Another key may belong to an account with other voices: fetch the list again.
            catalog[.elevenLabs] = nil
            if voiceProvider == .elevenLabs, !voices.contains(voice) { voice = voices[0] }
        case .anthropic:
            claudeClient = nil
            if conversation?.provider == .claude { conversation = nil }
        case .xAI:
            xAIClient = nil
            if conversation?.provider == .xAI { conversation = nil }
        }
    }

    /// Clients for the LLM providers. Built from the stored API keys on first use; tests supply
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

    /// Client for ElevenLabs. Built from the stored API key on first use; tests supply their own.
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
        if elevenLabsClient == nil, let key = keys.key(for: .elevenLabs) {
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
        speechTask = Task {
            do {
                try await fetchElevenLabsVoices()
                let (native, playback) = ElevenLabsClient.split(speed: speed)
                let audio = try await elevenLabs().speech(text: text, voiceID: voice.id, speed: native)
                try Task.checkCancellation()
                isSpeaking = true
                defer { isSpeaking = false }
                try await speechPlayer.play(audio, rate: playback)
            } catch is CancellationError {
            } catch {
                messages.append(Message(role: .notice, text: error.localizedDescription))
            }
        }
    }

    func stopSpeaking() {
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
            if claudeClient == nil, let key = keys.key(for: .anthropic) {
                claudeClient = ClaudeClient(apiKey: key)
            }
            guard let claudeClient else { throw ClaudeError.missingKey }
            session = ClaudeConversation(client: claudeClient, tools: mcp, transcript: transcript)
        case .xAI:
            if xAIClient == nil, let key = keys.key(for: .xAI) {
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
