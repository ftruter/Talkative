import AVFoundation

/// Plays synthesized speech. Tests substitute their own.
@MainActor
protocol SpeechPlaying: AnyObject {
    /// Plays the audio and returns when it has finished or been stopped.
    /// - Parameters:
    ///   - rate: playback speed, where 1 is as recorded.
    ///   - meter: called many times a second during playback with the strength of each frequency
    ///     band of what is being heard, as `Spectrum.magnitudes` gives them.
    func play(_ audio: Data, rate: Double, meter: @escaping @MainActor ([Float]) -> Void) async throws
    func stop()
}

/// Plays speech through the current audio output.
@MainActor
final class SpeechPlayer: NSObject, SpeechPlaying {
    /// The range AVAudioPlayer can play at without changing pitch.
    nonisolated static let rateRange = 0.5...2.0

    private var player: AVAudioPlayer?
    private var finished: CheckedContinuation<Void, Never>?
    private var metering: Task<Void, Never>?

    /// Time between frames of the sound animation, about what the microphone gives.
    private static let meterInterval = Duration.milliseconds(22)

    func play(_ audio: Data, rate: Double, meter: @escaping @MainActor ([Float]) -> Void) async throws {
        stop()
        // Audio that plays but cannot be decoded here is spoken without the animation.
        let waveform = await SpeechWaveform.decode(audio)
        try Task.checkCancellation()
        // On the Mac these do nothing; elsewhere they route playback past the silent switch and
        // alongside the microphone.
        AudioRoute.prepare()
        try AudioRoute.activate()

        let player = try AVAudioPlayer(data: audio)
        player.delegate = self
        player.enableRate = true
        player.rate = Float(min(max(rate, Self.rateRange.lowerBound), Self.rateRange.upperBound))
        self.player = player
        guard player.play() else {
            self.player = nil
            throw CocoaError(.fileReadUnknown)
        }
        if let waveform {
            metering = Task { [weak player] in
                while !Task.isCancelled, let player, player.isPlaying {
                    meter(waveform.bands(at: player.currentTime))
                    try? await Task.sleep(for: Self.meterInterval)
                }
            }
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { finished = $0 }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    func stop() {
        metering?.cancel()
        metering = nil
        player?.stop()
        player = nil
        finished?.resume()
        finished = nil
    }
}

extension SpeechPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { @MainActor in self.stop() }
    }
}
