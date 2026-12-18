import AVFoundation

/// Plays synthesized speech. Tests substitute their own.
@MainActor
protocol SpeechPlaying: AnyObject {
    /// Plays speech while it is still arriving, and returns when all of it has been heard or it
    /// has been stopped.
    /// - Parameters:
    ///   - audio: the speech, in pieces of any size.
    ///   - rate: playback speed, where 1 is as recorded.
    ///   - meter: called many times a second during playback with the strength of each frequency
    ///     band of what is being heard, as `Spectrum.magnitudes` gives them.
    func play(
        _ audio: LLMTransport.Body, format: SpeechFormat, rate: Double, meter: @escaping @MainActor ([Float]) -> Void
    ) async throws
    func stop()
}

/// How a provider encodes speech.
enum SpeechFormat: Sendable {
    /// 16-bit little-endian mono samples at `SpeechFormat.sampleRate`, with no header. Can be
    /// played as it arrives.
    case pcm
    /// A whole MP3 file, which is decoded once it has all arrived.
    case mp3

    static let sampleRate = 24000.0
}

/// One sentence of a reply, as audio.
struct SpeechClip: Sendable {
    var audio: LLMTransport.Body
    var format: SpeechFormat
    var rate: Double
}

/// Plays speech through the current audio output, starting as soon as the first samples arrive.
@MainActor
final class SpeechPlayer: SpeechPlaying {
    /// The range of playback speeds offered. Pitch is kept the same across it.
    nonisolated static let rateRange = 0.5...2.0

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    #if !os(watchOS)
    private let speed = AVAudioUnitTimePitch()
    #endif
    private var isWired = false
    /// Resumed when the audio being played has been heard to its end, or stopped.
    private var finished: CheckedContinuation<Void, Never>?
    /// Tells one `play` from the next, so a late report about an earlier one is ignored.
    private var playing = 0
    /// What has been queued of the audio being played, for the sound animation.
    private var waveform = SpeechWaveform(sampleRate: SpeechFormat.sampleRate)
    private var metering: Task<Void, Never>?

    /// Time between frames of the sound animation, about what the microphone gives.
    private static let meterInterval = Duration.milliseconds(22)

    private nonisolated static var format: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: SpeechFormat.sampleRate, channels: 1)!
    }

    func play(
        _ audio: LLMTransport.Body, format: SpeechFormat, rate: Double, meter: @escaping @MainActor ([Float]) -> Void
    ) async throws {
        stop()
        // On the Mac these do nothing; elsewhere they route playback past the silent switch and
        // alongside the microphone.
        AudioRoute.prepare()
        try AudioRoute.activate()
        try start(rate: rate)
        playing += 1
        let current = playing
        waveform = SpeechWaveform(sampleRate: SpeechFormat.sampleRate)
        metering = Task { [weak self] in
            while !Task.isCancelled, let self, current == self.playing {
                if let time = self.playbackTime { meter(self.waveform.bands(at: time)) }
                try? await Task.sleep(for: Self.meterInterval)
            }
        }
        defer { if current == playing { metering?.cancel() } }

        try await withTaskCancellationHandler {
            var samples = SampleReader()
            switch format {
            case .pcm:
                for try await chunk in audio {
                    guard current == playing else { return }
                    queue(samples.read(chunk))
                }
            case .mp3:
                let decoded = try MP3.samples(from: try await LLMTransport.collect(audio))
                guard current == playing else { return }
                queue(samples.read(decoded))
            }
            guard current == playing else { return }
            // Buffers play in the order scheduled, so when a last, silent one has been played
            // everything before it has been heard.
            await withCheckedContinuation { continuation in
                finished = continuation
                Self.schedule([0], on: node) { [weak self] in
                    Task { @MainActor in
                        if current == self?.playing { self?.finish() }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    /// How far into the queued audio playback has got, in seconds.
    private var playbackTime: TimeInterval? {
        guard let rendered = node.lastRenderTime, let time = node.playerTime(forNodeTime: rendered) else { return nil }
        return Double(time.sampleTime) / time.sampleRate
    }

    private func queue(_ samples: [Int16]) {
        let samples = samples.map { Float($0) / 32768 }
        waveform.append(samples)
        Self.schedule(samples, on: node)
    }

    func stop() {
        playing += 1
        metering?.cancel()
        metering = nil
        node.stop()
        finish()
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }

    private func start(rate: Double) throws {
        if !isWired {
            isWired = true
            engine.attach(node)
            #if os(watchOS)
            engine.connect(node, to: engine.mainMixerNode, format: Self.format)
            #else
            engine.attach(speed)
            engine.connect(node, to: speed, format: Self.format)
            engine.connect(speed, to: engine.mainMixerNode, format: Self.format)
            #endif
            // The engine stops when the output changes, say to headphones. Give up on what was
            // playing rather than wait for audio that will never be heard; the next `play`
            // starts the engine again.
            NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.stop() }
            }
        }
        #if !os(watchOS)
        // Apple Watch has no audio unit that changes speed without changing pitch, so there
        // speech plays at the speed it was synthesized at.
        speed.rate = Float(min(max(rate, Self.rateRange.lowerBound), Self.rateRange.upperBound))
        #endif
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        node.play()
    }

    /// Queues samples to play after those already queued. Called from a nonisolated context
    /// because the report of their having played arrives on an audio thread.
    private nonisolated static func schedule(
        _ samples: [Float], on node: AVAudioPlayerNode, played: (@Sendable () -> Void)? = nil
    ) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            played?()
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (index, sample) in samples.enumerated() {
            channel[index] = sample
        }
        if let played {
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in played() }
        } else {
            node.scheduleBuffer(buffer)
        }
    }
}

/// Turns pieces of a byte stream into 16-bit little-endian samples. A piece may end half-way
/// through a sample; the odd byte is kept for the next piece.
struct SampleReader {
    private var leftover: UInt8?

    mutating func read(_ chunk: Data) -> [Int16] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(chunk.count + 1)
        if let leftover { bytes.append(leftover) }
        bytes.append(contentsOf: chunk)
        leftover = bytes.count % 2 == 1 ? bytes.removeLast() : nil
        return stride(from: 0, to: bytes.count, by: 2).map {
            Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
        }
    }
}
