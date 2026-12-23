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
    /// The LLM providers offered in the controls and to the `select_provider` tool.
    var llmProviders = LLMProvider.usable
    var voice: Voice = VoiceProvider.elevenLabs.voices[0]
    var language: STTLanguage = .preferred
    /// Speaker speed multiplier, within `speedRange`.
    var speed = 1.0
    var messages: [Message] = []
    /// True from sending a message until the LLM's reply is complete.
    private(set) var isResponding = false
    /// True until the first words of the reply arrive.
    var isAwaitingReply: Bool { isResponding && messages.last?.role != .assistant }
    /// True while what the user said is being turned into text.
    private(set) var isTranscribing = false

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
        audio.shouldCapture = { [weak self] in self?.canHear ?? false }
        audio.onUtterance = { [weak self] utterance in
            Task { await self?.hear(utterance) }
        }
        audio.onSpeechStart = { [weak self] in self?.interrupt() }
        audio.onSpeechAbandoned = { [weak self] in self?.resumeSpeaking() }
        #if DEBUG
        // Launch with `-sampleConversation YES` to see the conversation populated.
        if UserDefaults.standard.bool(forKey: "sampleConversation") {
            messages = Self.sampleMessages
        }
        #endif
    }

    // MARK: API keys

    /// Where API keys are kept. A plain `AppModel()` keeps them in memory; the running app uses the
    /// Keychain, which iCloud shares with the user's other devices.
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
        forgetClient(of: provider)
    }

    /// Looks at the stored keys again. iCloud Keychain can bring a key entered on another device,
    /// or take one away, while the app is running, and does not say when it has.
    func refreshKeys() {
        providersWithKey = Self.providers(withKeyIn: keys)
        let inUse: [APIKeyProvider: String?] = [
            .elevenLabs: elevenLabsClient?.apiKey, .anthropic: claudeClient?.apiKey, .xAI: xAIClient?.apiKey,
        ]
        for case let (provider, used?) in inUse where keys.key(for: provider) != used {
            forgetClient(of: provider)
        }
    }

    /// Drops whatever was built with the old key. A dropped conversation restarts from the visible
    /// messages, so the thread is kept.
    private func forgetClient(of provider: APIKeyProvider) {
        switch provider {
        case .elevenLabs:
            elevenLabsClient = nil
            forgetVoices(of: .elevenLabs)
        case .anthropic:
            claudeClient = nil
            if conversation?.provider == .claude { conversation = nil }
        case .xAI:
            xAIClient = nil
            if conversation?.provider == .xAI { conversation = nil }
            forgetVoices(of: .xAI)
        }
    }

    /// Another key may belong to an account with other voices, so the list is fetched again.
    private func forgetVoices(of provider: VoiceProvider) {
        catalog[provider] = nil
        if voiceProvider == provider, !voices.contains(voice) { voice = voices[0] }
    }

    /// Clients for the LLM providers. Built from the stored API keys on first use; tests supply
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

    // MARK: Speech-to-text

    /// False while the app is busy with the last thing said. While the app is talking it can
    /// only hear if its own voice is being removed from the microphone input; otherwise it would
    /// transcribe itself.
    var canHear: Bool {
        !isResponding && !isTranscribing && (!isSpeaking || audio.cancelsEcho)
    }

    /// True while a spoken reply is held because the user seems to be speaking over it. It
    /// carries on if what was heard turns out not to be them, and stops if it was.
    private(set) var isSpeechPaused = false

    /// The user seems to have started to speak over a reply. The reply is held, not stopped: a
    /// cough, a door or an echo of the reply itself sounds much the same at this point. What
    /// decides it is `hear`, once they pause and what they said has been transcribed.
    func interrupt() {
        guard isSpeaking, !isSpeechPaused else { return }
        isSpeechPaused = true
        speechPlayer?.pause()
    }

    /// Lets a held reply carry on: the sound was not the user interjecting.
    func resumeSpeaking() {
        guard isSpeechPaused else { return }
        isSpeechPaused = false
        speechPlayer?.resume()
    }

    /// Transcribes what the user said with the selected voice provider, in the selected language,
    /// and sends it to the LLM. A reply held by `interrupt` carries on unless this turns out to
    /// be recognisable speech from the user.
    func hear(_ utterance: Utterance) async {
        guard canHear else {
            resumeSpeaking()
            return
        }
        isTranscribing = true
        let text: String
        do {
            let provider = voiceProvider, language = language
            guard let wav = WAV.encode(utterance) else { throw TranscriptionError.unreadableAudio }
            switch provider {
            case .elevenLabs: text = try await elevenLabs().transcribe(wav: wav, language: language)
            case .xAI: text = try await xAI().transcribe(wav: wav, language: language)
            }
        } catch {
            isTranscribing = false
            messages.append(Message(role: .notice, text: error.localizedDescription))
            resumeSpeaking()
            return
        }
        isTranscribing = false
        // Noise that held no words comes back empty. While a reply is being spoken, the
        // microphone may also catch what echo cancellation let through of the reply itself.
        guard Self.isSpeech(text), !(isSpeaking && Self.isEcho(text, of: spokenText)) else {
            resumeSpeaking()
            return
        }
        await send(text)
    }

    /// Whether a transcription holds any words.
    static func isSpeech(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// Whether `text` is a stretch of `reply`, ignoring case and punctuation, as a transcription
    /// of the app's own voice would be.
    static func isEcho(_ text: String, of reply: String) -> Bool {
        func words(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let heard = words(text)
        return !heard.isEmpty && words(reply).contains(heard)
    }

    private func xAI() throws -> XAIClient {
        if xAIClient == nil, let key = keys.key(for: .xAI) {
            xAIClient = XAIClient(apiKey: key)
        }
        guard let xAIClient else { throw XAIError.missingKey }
        return xAIClient
    }

    // MARK: Voices and speech

    /// Client for ElevenLabs. Built from the stored API key on first use; tests supply their own.
    @ObservationIgnored var elevenLabsClient: ElevenLabsClient?
    /// Plays spoken replies. Nil means replies are shown but not spoken.
    @ObservationIgnored var speechPlayer: (any SpeechPlaying)?
    /// The reply being spoken, if any. Ends when the last of it has been heard.
    @ObservationIgnored private(set) var speechTask: Task<Void, Never>?
    /// Takes the sentences of the reply being spoken, in order, as they become known.
    @ObservationIgnored private var sentenceFeed: AsyncStream<String>.Continuation?
    /// What `speechID` becomes when the first sentence of the reply being awaited is sent off.
    @ObservationIgnored private var awaitedSpeechID: UUID?
    /// The sentences of the reply being spoken, for telling an echo of it from the user.
    @ObservationIgnored private var spokenText = ""

    /// The voices the current voice provider offers.
    var voices: [Voice] { voices(for: voiceProvider) }

    func voices(for provider: VoiceProvider) -> [Voice] {
        catalog[provider] ?? provider.voices
    }

    /// Fetches the providers' real voices. Does nothing when speech is off; failures are left for
    /// `speak` to report, so a missing key does not greet the user with an error.
    func loadVoices() async {
        guard speechPlayer != nil else { return }
        for provider in VoiceProvider.allCases {
            try? await fetchVoices(for: provider)
        }
    }

    private func fetchVoices(for provider: VoiceProvider) async throws {
        guard catalog[provider] == nil else { return }
        let fetched = switch provider {
        case .elevenLabs: try await elevenLabs().voices()
        case .xAI: try await xAI().voices()
        }
        guard !fetched.isEmpty, catalog[provider] == nil else { return }
        // Keep the selection if the real list has a voice of the same name.
        let selected = voiceProvider == provider ? fetched.first { $0.name == voice.name } ?? fetched[0] : nil
        catalog[provider] = fetched
        if let selected { voice = selected }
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
        let id = UUID()
        awaitedSpeechID = id
        spokenText = ""
        let (sentences, feed) = AsyncStream<String>.makeStream()
        sentenceFeed = feed
        speechTask = Task {
            await speak(sentences, through: speechPlayer, id: id)
            // A reply that was stopped or replaced has already been cleared away.
            if speechID == id { endSpeech() }
        }
    }

    /// Sends a sentence off to be spoken. The reply counts as being spoken from the first one.
    private func say(_ sentence: String) {
        guard let sentenceFeed else { return }
        if let awaitedSpeechID {
            speechID = awaitedSpeechID
            self.awaitedSpeechID = nil
        }
        spokenText += " " + sentence
        sentenceFeed.yield(sentence)
    }

    /// Plays each sentence's audio in turn. The audio is fetched by a second task, so the next
    /// sentence is already arriving while this one is heard.
    private func speak(_ sentences: AsyncStream<String>, through player: any SpeechPlaying, id: UUID) async {
        let (clips, queue) = AsyncStream<SpeechClip>.makeStream()
        let fetching = Task {
            defer { queue.finish() }
            try await synthesize(sentences) { queue.yield($0) }
        }
        await withTaskCancellationHandler {
            do {
                for await clip in clips {
                    try await player.play(clip.audio, format: clip.format, rate: clip.rate) { [weak self] bands in
                        guard let self, self.speechID == id else { return }
                        self.speechSpectrum = Spectrum.levels(from: bands, smoothed: &self.smoothedSpeechBands)
                    }
                }
                try await fetching.value
            } catch {
                fetching.cancel()
                // A request cut short by stopping fails in its own way; that is not worth a notice.
                if !Task.isCancelled {
                    messages.append(Message(role: .notice, text: error.localizedDescription))
                }
            }
        } onCancel: {
            fetching.cancel()
        }
    }

    /// Asks the voice provider for each sentence's audio, one request at a time, handing each on
    /// as soon as it starts to arrive. The provider, voice and speed are read afresh for every
    /// sentence, so a change made by a tool half-way through a reply is heard in the rest of it.
    private func synthesize(_ sentences: AsyncStream<String>, onClip: (SpeechClip) -> Void) async throws {
        var said = ""
        for await sentence in sentences {
            let provider = voiceProvider
            // The starter voices are names only: the real list has the ids to ask for.
            try await fetchVoices(for: provider)
            let voiceID = voices(for: provider).contains(voice) ? voice.id : voices(for: provider)[0].id
            let (clip, feed) = LLMTransport.Body.makeStream()
            switch provider {
            case .elevenLabs:
                let split = ElevenLabsClient.split(speed: speed)
                let audio = try await elevenLabs().speech(
                    text: sentence, previousText: said.isEmpty ? nil : String(said.suffix(300)),
                    voiceID: voiceID, speed: split.native)
                onClip(SpeechClip(audio: clip, format: .pcm, rate: split.playback))
                do {
                    for try await chunk in audio { feed.yield(chunk) }
                    feed.finish()
                } catch {
                    feed.finish(throwing: error)
                    throw error
                }
            case .xAI:
                // xAI sends a sentence's audio whole.
                let split = XAIClient.split(speed: speed)
                let audio = try await xAI().speech(text: sentence, voiceID: voiceID, speed: split.native)
                onClip(SpeechClip(audio: clip, format: .mp3, rate: split.playback))
                feed.yield(audio)
                feed.finish()
            }
            said += (said.isEmpty ? "" : " ") + sentence
        }
    }

    /// Stops the reply being spoken, or about to be.
    func stopSpeaking() {
        sentenceFeed?.finish()
        sentenceFeed = nil
        awaitedSpeechID = nil
        isSpeechPaused = false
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
            if claudeClient == nil, let key = keys.key(for: .anthropic) {
                claudeClient = ClaudeClient(apiKey: key)
            }
            guard let claudeClient else { throw ClaudeError.missingKey }
            session = ClaudeConversation(client: claudeClient, tools: mcp, transcript: transcript)
        case .xAI:
            session = XAIConversation(client: try xAI(), tools: mcp, transcript: transcript)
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

enum TranscriptionError: Error, LocalizedError {
    case unreadableAudio

    var errorDescription: String? {
        "The recording of what you said could not be prepared for transcription."
    }
}
