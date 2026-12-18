import Foundation
import Testing
@testable import Talkative

/// Plays until told to stop, like a reply that is still being spoken.
@MainActor
private final class HeldPlayer: SpeechPlaying {
    private var finished: CheckedContinuation<Void, Never>?
    private(set) var stops = 0
    /// True once the audio has arrived and is being played.
    var isPlaying: Bool { finished != nil }

    func play(
        _ audio: LLMTransport.Body, format: SpeechFormat, rate: Double, meter: @escaping @MainActor ([Float]) -> Void
    ) async throws {
        await withCheckedContinuation { finished = $0 }
    }

    func stop() {
        stops += 1
        finished?.resume()
        finished = nil
    }
}

@Suite("Hands-free conversation")
@MainActor
struct HandsFreeTests {
    private func model(_ api: StubAPI, player: any SpeechPlaying) -> AppModel {
        let model = AppModel()
        model.claudeClient = api.client
        model.elevenLabsClient = api.elevenLabsClient
        model.speechPlayer = player
        return model
    }

    /// Feeds the microphone sound of one loudness, in 20 ms buffers.
    private func feed(_ audio: AudioMonitor, _ power: Float, seconds: Double) {
        let buffer = [Float](repeating: power.squareRoot(), count: 320)
        for _ in 0..<Int((seconds / 0.02).rounded()) {
            audio.ingest(power: power, samples: buffer, sampleRate: 16_000, at: 0)
        }
    }

    private static let quiet: Float = 1e-7
    private static let loud: Float = 1e-2

    /// Waits for work started from a callback to catch up.
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static let voices = voicePage([(id: "v1", name: "Rachel")])

    @Test("The start of speech is announced once for each utterance, and not for brief noise")
    func speechStart() {
        let audio = AudioMonitor()
        var starts = 0, heard = 0
        audio.onSpeechStart = { starts += 1 }
        audio.onUtterance = { _ in heard += 1 }
        feed(audio, Self.quiet, seconds: 0.5)
        feed(audio, Self.loud, seconds: 0.2)
        #expect(starts == 0)
        feed(audio, Self.quiet, seconds: 1.5)
        #expect(starts == 0)

        feed(audio, Self.loud, seconds: 0.2)
        #expect(starts == 0)
        feed(audio, Self.loud, seconds: 0.8)
        #expect(starts == 1)
        #expect(heard == 0)
        feed(audio, Self.quiet, seconds: 1)
        #expect(heard == 1)

        feed(audio, Self.loud, seconds: 1)
        #expect(starts == 2)
    }

    @Test("Nothing is announced while the microphone is not being taken in")
    func speechStartWhileDeaf() {
        let audio = AudioMonitor()
        var starts = 0
        audio.onSpeechStart = { starts += 1 }
        audio.shouldCapture = { false }
        feed(audio, Self.quiet, seconds: 0.5)
        feed(audio, Self.loud, seconds: 1)
        #expect(starts == 0)
    }

    @Test("Without echo cancellation the app is deaf while it speaks, so it cannot answer itself")
    func deafWhileSpeaking() async {
        let api = StubAPI([Self.voices, audio])
        let player = HeldPlayer()
        let model = model(api, player: player)
        model.speak("A long reply.")
        #expect(!model.canHear)
        // `isSpeaking` is already true while the audio is on its way; wait until it plays.
        await eventually { player.isPlaying }
        #expect(model.isSpeaking)

        // The app's own voice, loud in the microphone, then a pause.
        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 1)
        feed(model.audio, Self.quiet, seconds: 1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.isSpeaking)
        #expect(model.messages.isEmpty)
        #expect(api.requests.count == 2)

        model.stopSpeaking()
        #expect(model.canHear)
    }

    @Test("With echo cancellation, speaking over a reply stops it and what was said is answered")
    func interruption() async {
        let api = StubAPI([Self.voices, audio, scribe("Stop, tell me something else."), reply([text("Of course.")]), audio])
        let player = HeldPlayer()
        let model = model(api, player: player)
        model.audio.cancelsEcho = true
        model.speak("A long reply.")
        #expect(model.canHear)
        // `isSpeaking` is already true while the audio is on its way; wait until it plays.
        await eventually { player.isPlaying }

        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.2)
        #expect(model.isSpeaking)
        // The reply stops as soon as the user is clearly speaking, not when they pause.
        feed(model.audio, Self.loud, seconds: 0.2)
        await eventually { !model.isSpeaking }
        #expect(!model.isSpeaking)
        #expect(player.stops >= 1)
        #expect(model.messages.isEmpty)

        feed(model.audio, Self.loud, seconds: 0.6)
        feed(model.audio, Self.quiet, seconds: 1)
        // The reply joins the conversation with its first words; wait for the rest.
        await eventually { model.messages.count == 2 && !model.isResponding }
        #expect(model.messages.map(\.text) == ["Stop, tell me something else.", "Of course."])
        #expect(model.messages.map(\.role) == [.user, .assistant])
        model.stopSpeaking()
    }

    @Test("Several turns are exchanged by voice alone")
    func turns() async {
        let api = StubAPI([
            scribe("Hello."), reply([text("Hi there.")]), Self.voices, audio,
            scribe("How are you?"), reply([text("Very well.")]), audio,
            scribe("Goodbye."), reply([text("Bye.")]), audio,
        ])
        let model = model(api, player: StubPlayer())
        for turn in 1...3 {
            feed(model.audio, Self.quiet, seconds: 0.5)
            feed(model.audio, Self.loud, seconds: 1)
            feed(model.audio, Self.quiet, seconds: 1)
            await eventually { model.messages.count == turn * 2 && !model.isResponding }
            await model.speechTask?.value
            #expect(model.canHear)
        }
        #expect(model.messages.map(\.text) == ["Hello.", "Hi there.", "How are you?", "Very well.", "Goodbye.", "Bye."])
        #expect(model.messages.allSatisfy { $0.role != .notice })
    }

    @Test("Interrupting when nothing is being spoken does nothing")
    func nothingToInterrupt() {
        let player = StubPlayer()
        let model = model(StubAPI([]), player: player)
        model.interrupt()
        #expect(player.stops == 0)
    }
}
