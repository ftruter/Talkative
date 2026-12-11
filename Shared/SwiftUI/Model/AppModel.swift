import Foundation
import Observation

/// Everything the interface shows and edits.
@MainActor
@Observable
final class AppModel {
    var voiceProvider: VoiceProvider = .elevenLabs {
        didSet {
            if !voiceProvider.voices.contains(voice) {
                voice = voiceProvider.voices[0]
            }
        }
    }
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

    init() {
        #if DEBUG
        // Launch with `-sampleConversation YES` to see the conversation populated.
        if UserDefaults.standard.bool(forKey: "sampleConversation") {
            messages = Self.sampleMessages
        }
        #endif
    }

    /// Client for Claude. Built from the bundled API key on first use; tests supply their own.
    @ObservationIgnored var claudeClient: ClaudeClient?
    @ObservationIgnored private var claude: ClaudeConversation?

    /// Adds what the user said to the conversation and fetches the LLM's reply.
    func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        messages.append(Message(role: .user, text: text))
        isResponding = true
        defer { isResponding = false }

        // Remember who was asked: a tool call may switch provider before the reply arrives.
        let provider = llmProvider
        do {
            switch provider {
            case .claude:
                let reply = try await claudeConversation().reply(to: text)
                messages.append(Message(role: .assistant, text: reply, author: provider.name))
            case .siri, .xAI:
                messages.append(Message(role: .notice, text: "\(provider.name) is not connected yet. Switch the LLM provider to Claude."))
            }
        } catch {
            messages.append(Message(role: .notice, text: error.localizedDescription))
        }
    }

    private func claudeConversation() throws -> ClaudeConversation {
        if let claude { return claude }
        if claudeClient == nil, let key = Secrets.load().anthropic {
            claudeClient = ClaudeClient(apiKey: key)
        }
        guard let claudeClient else { throw ClaudeError.missingKey }
        let conversation = ClaudeConversation(client: claudeClient, tools: mcp)
        claude = conversation
        return conversation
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
