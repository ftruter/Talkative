import Foundation
import Testing
@testable import Talkative

/// Plays until told to stop, like a reply that is still being spoken.
@MainActor
private final class HeldPlayer: SpeechPlaying {
    private var finished: CheckedContinuation<Void, Never>?
    private(set) var stops = 0
    private(set) var pauses = 0
    private(set) var resumes = 0
    /// True once the audio has arrived and is being played.
    var isPlaying: Bool { finished != nil }

    func play(
        _ audio: LLMTransport.Body, format: SpeechFormat, rate: Double, meter: @escaping @MainActor ([Float]) -> Void
    ) async throws {
        await withCheckedContinuation { finished = $0 }
    }

    func pause() { pauses += 1 }

    func resume() { resumes += 1 }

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
        // A click: too short to be anything.
        feed(audio, Self.quiet, seconds: 0.5)
        feed(audio, Self.loud, seconds: 0.2)
        #expect(starts == 0)
        feed(audio, Self.quiet, seconds: 1.5)
        #expect(starts == 0)
        #expect(heard == 0)

        // A short sound is still sent once it ends, but is not announced as speech.
        feed(audio, Self.loud, seconds: 0.4)
        #expect(starts == 0)
        feed(audio, Self.quiet, seconds: 1)
        #expect(starts == 0)
        #expect(heard == 1)

        // Sustained sound is announced well before the pause that ends it.
        feed(audio, Self.loud, seconds: 0.4)
        #expect(starts == 0)
        feed(audio, Self.loud, seconds: 0.6)
        #expect(starts == 1)
        #expect(heard == 1)
        feed(audio, Self.quiet, seconds: 1)
        #expect(heard == 2)

        feed(audio, Self.loud, seconds: 1)
        #expect(starts == 2)
    }

    @Test("Announced speech that is never handed on is reported as abandoned")
    func speechAbandoned() {
        let audio = AudioMonitor()
        var capturing = true
        var starts = 0, abandoned = 0, heard = 0
        audio.shouldCapture = { capturing }
        audio.onSpeechStart = { starts += 1 }
        audio.onSpeechAbandoned = { abandoned += 1 }
        audio.onUtterance = { _ in heard += 1 }
        feed(audio, Self.quiet, seconds: 0.5)
        feed(audio, Self.loud, seconds: 0.6)
        #expect(starts == 1)
        // The app goes deaf before the user pauses, say because a reply arrives.
        capturing = false
        feed(audio, Self.loud, seconds: 0.1)
        #expect(abandoned == 1)
        #expect(heard == 0)

        // Speech that completes normally is not abandoned.
        capturing = true
        feed(audio, Self.quiet, seconds: 1.5)
        feed(audio, Self.loud, seconds: 0.6)
        feed(audio, Self.quiet, seconds: 1)
        #expect(starts == 2)
        #expect(heard == 1)
        #expect(abandoned == 1)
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

    /// A reply being spoken with echo cancellation on, so the microphone stays open.
    private func speakingReply(_ api: StubAPI, player: HeldPlayer) async -> AppModel {
        let model = model(api, player: player)
        model.audio.cancelsEcho = true
        model.speak("A long reply about the weather in Cambridge.")
        #expect(model.canHear)
        // `isSpeaking` is already true while the audio is on its way; wait until it plays.
        await eventually { player.isPlaying }
        // Starting to speak stops whatever was being said before; that is the one stop so far.
        #expect(player.stops == 1)
        return model
    }

    @Test("With echo cancellation, speaking over a reply holds it, and once the words are recognised it stops and is answered")
    func interruption() async {
        let api = StubAPI([Self.voices, audio, scribe("Stop, tell me something else."), reply([text("Of course.")]), audio])
        let player = HeldPlayer()
        let model = await speakingReply(api, player: player)

        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.4)
        #expect(player.pauses == 0)
        // The reply is held as soon as the user seems to be speaking, not when they pause…
        feed(model.audio, Self.loud, seconds: 0.2)
        #expect(player.pauses == 1)
        #expect(model.isSpeechPaused)
        // …but not stopped: what was heard might yet turn out not to be them.
        #expect(model.isSpeaking)
        #expect(player.stops == 1)
        #expect(model.messages.isEmpty)

        feed(model.audio, Self.loud, seconds: 0.4)
        feed(model.audio, Self.quiet, seconds: 1)
        // The reply joins the conversation with its first words; wait for the rest.
        await eventually { model.messages.count == 2 && !model.isResponding }
        #expect(player.stops >= 2)
        #expect(!model.isSpeechPaused)
        #expect(model.messages.map(\.text) == ["Stop, tell me something else.", "Of course."])
        #expect(model.messages.map(\.role) == [.user, .assistant])
        model.stopSpeaking()
    }

    @Test("A cough over a reply holds it briefly and it carries on, with nothing sent")
    func coughResumes() async {
        let api = StubAPI([Self.voices, audio, scribe("")])
        let player = HeldPlayer()
        let model = await speakingReply(api, player: player)

        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.6)
        #expect(player.pauses == 1)
        feed(model.audio, Self.quiet, seconds: 1)
        await eventually { player.resumes == 1 }
        #expect(player.resumes == 1)
        #expect(player.stops == 1)
        #expect(!model.isSpeechPaused)
        #expect(model.isSpeaking)
        #expect(model.messages.isEmpty)
        // The recording was transcribed, and nothing was sent to the LLM.
        #expect(api.requests.count == 3)
        model.stopSpeaking()
    }

    @Test("An echo of the reply itself is not an interruption")
    func echoResumes() async {
        let api = StubAPI([Self.voices, audio, scribe("The weather in Cambridge.")])
        let player = HeldPlayer()
        let model = await speakingReply(api, player: player)

        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.6)
        feed(model.audio, Self.quiet, seconds: 1)
        await eventually { player.resumes == 1 }
        #expect(player.resumes == 1)
        #expect(player.stops == 1)
        #expect(model.isSpeaking)
        #expect(model.messages.isEmpty)
        model.stopSpeaking()
    }

    @Test("A failed transcription of an interjection is reported and the reply carries on")
    func failedInterjection() async {
        let api = StubAPI([Self.voices, audio, (500, ["detail": ["message": "Scribe is down"]])])
        let player = HeldPlayer()
        let model = await speakingReply(api, player: player)

        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.6)
        feed(model.audio, Self.quiet, seconds: 1)
        await eventually { player.resumes == 1 }
        #expect(model.isSpeaking)
        #expect(model.messages.map(\.role) == [.notice])
        model.stopSpeaking()
    }

    @Test("Stopping a held reply clears the hold", arguments: [false, true])
    func stopWhileHeld(byUser: Bool) async {
        let api = StubAPI([Self.voices, audio, reply([text("Hello.")]), audio])
        let player = HeldPlayer()
        let model = await speakingReply(api, player: player)
        feed(model.audio, Self.quiet, seconds: 0.5)
        feed(model.audio, Self.loud, seconds: 0.6)
        #expect(model.isSpeechPaused)
        if byUser {
            model.stopSpeaking()
        } else {
            await model.send("Hello?")
        }
        #expect(!model.isSpeechPaused)
        #expect(player.stops >= 2)
        model.stopSpeaking()
    }

    @Test("Echoes are told from speech by being a stretch of the reply", arguments: [
        ("The weather in Cambridge", true), ("weather in CAMBRIDGE!", true), ("Stop", false),
        ("Tell me about Oxford", false), ("", false),
    ])
    func echoes(heard: String, isEcho: Bool) {
        #expect(AppModel.isEcho(heard, of: "A long reply about the weather in Cambridge.") == isEcho)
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
