import AVFoundation

/// The samples of a spoken reply, decoded up front so the sound animation can follow playback.
struct SpeechWaveform: Sendable {
    /// The first channel.
    let samples: [Float]
    let sampleRate: Double

    /// Samples analysed per frame of the animation, matching the microphone's buffers.
    static let frameLength = 1024
    /// Synthesized speech is recorded much louder than a microphone hears a voice. This brings it
    /// down to the level the animation is tuned for.
    static let gain: Float = 0.25

    init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    /// Decodes compressed audio such as MP3. Nil if it cannot be read.
    ///
    /// Not isolated, so awaiting it from the main actor decodes in the background.
    static func decode(_ audio: Data) async -> SpeechWaveform? {
        // AVAudioFile reads only from disk.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try audio.write(to: url)
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard file.length > 0, file.length <= Int64(UInt32.max),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))
            else { return nil }
            try file.read(into: buffer)
            guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return nil }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            return SpeechWaveform(samples: samples, sampleRate: format.sampleRate)
        } catch {
            return nil
        }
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
