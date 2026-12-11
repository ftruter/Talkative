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
        Message(role: .assistant, text: "Loud and clear. The background is fairly quiet, so transcription should be accurate."),
        Message(role: .user, text: "Switch to a different voice and speak a little faster."),
        Message(role: .assistant, text: "Done. How does this sound?"),
        Message(role: .user, text: "Better. What's the average noise level over the last minute?"),
        Message(role: .assistant, text: "About minus 52 decibels, with a signal-to-noise ratio near 30."),
    ]

    static var sample: AppModel {
        let model = AppModel()
        model.messages = sampleMessages
        return model
    }
}
#endif
