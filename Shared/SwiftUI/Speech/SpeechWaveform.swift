import Foundation

/// The samples of the speech being played, kept as they are queued so the sound animation can
/// follow playback.
struct SpeechWaveform: Sendable {
    private(set) var samples: [Float]
    let sampleRate: Double

    /// Samples analysed per frame of the animation, matching the microphone's buffers.
    static let frameLength = 1024
    /// Synthesized speech is recorded much louder than a microphone hears a voice. This brings it
    /// down to the level the animation is tuned for.
    static let gain: Float = 0.25

    init(samples: [Float] = [], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    mutating func append(_ more: [Float]) {
        samples += more
    }

    /// The strength of each frequency band around `time` seconds into the audio, as
    /// `Spectrum.magnitudes` gives them. Silence beyond either end.
    func bands(at time: TimeInterval) -> [Float] {
        let centre = Int(time * sampleRate)
        let start = max(0, centre - Self.frameLength / 2)
        let end = min(samples.count, start + Self.frameLength)
        guard start < end else { return [Float](repeating: 0, count: Spectrum.bandCount) }
        return samples[start..<end].withUnsafeBufferPointer { frame in
            Spectrum.magnitudes(of: frame).map { $0 * Self.gain }
        }
    }
}
