import AVFoundation
import Observation

/// Tracks the current microphone and speaker and, while listening, meters the microphone and
/// picks out what the user says.
@MainActor
@Observable
final class AudioMonitor {
    private(set) var micSource: String?
    private(set) var speakerOutput: String?
    /// The input split into frequency bands, lowest first, each 0...1. Drives the sound animation.
    private(set) var spectrum = [Float](repeating: 0, count: Spectrum.bandCount)
    /// The overall input level, 0...1.
    private(set) var level: Float = 0
    @ObservationIgnored private var smoothedBands = [Float](repeating: 0, count: Spectrum.bandCount)
    private(set) var isRunning = false
    /// Microphone power over the last hour of listening, for the noise tools.
    private(set) var history = LevelHistory()
    /// Why listening could not start, if it could not.
    private(set) var problem: String?

    /// Receives each thing the user says, once they pause.
    @ObservationIgnored var onUtterance: ((Utterance) -> Void)?
    /// Asked before each buffer whether speech should be picked out of it. While this says no,
    /// say because the app itself is talking, the input is metered but not kept.
    @ObservationIgnored var shouldCapture: () -> Bool = { true }
    /// Called once for each utterance, when the user seems to have started to speak and well
    /// before they pause. A spoken reply is held while what they said is checked: the sound may
    /// yet turn out to be a cough or an echo of the reply itself.
    @ObservationIgnored var onSpeechStart: (() -> Void)?
    /// Called when sound announced through `onSpeechStart` ends without reaching `onUtterance`,
    /// so a held reply can carry on.
    @ObservationIgnored var onSpeechAbandoned: (() -> Void)?
    /// True while the system is removing the app's own output from the microphone input, so the
    /// microphone can stay open while a reply is spoken. Set when listening starts.
    var cancelsEcho = false
    /// Loud sound must last this long to count as the user starting to speak. Longer than the
    /// detector's own onset, so a cough, a knock or a word of echo does not hold up a reply.
    static let speechStart: TimeInterval = 0.5
    @ObservationIgnored private var detector = UtteranceDetector()
    /// True once `onSpeechStart` has been called for the utterance in progress.
    @ObservationIgnored private var announcedSpeech = false

    @ObservationIgnored private let engine = AVAudioEngine()

    init() {
        AudioRoute.prepare()
        refreshRoute()
        Task { [weak self] in
            for await _ in AudioRoute.changes() {
                self?.refreshRoute()
            }
        }
    }

    func start() async {
        guard !isRunning else { return }
        problem = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = "Microphone access is turned off for Talkative."
            return
        }
        do {
            try AudioRoute.activate()
            refreshRoute()
            guard AudioRoute.inputAvailable else {
                problem = "No microphone is connected."
                return
            }
            // Echo cancellation is what lets the user talk over a reply. Where the system will
            // not provide it, listening still works and pauses while the app speaks.
            do {
                try run(cancellingEcho: true)
            } catch {
                try run(cancellingEcho: false)
            }
            isRunning = true
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Starts the engine with the meter on the microphone.
    private func run(cancellingEcho: Bool) throws {
        let input = engine.inputNode
        // Voice processing can only change while the engine is stopped, and changes the format.
        if input.isVoiceProcessingEnabled != cancellingEcho {
            try input.setVoiceProcessingEnabled(cancellingEcho)
        }
        #if os(iOS) || os(macOS) || os(visionOS)
        if cancellingEcho {
            // Voice processing turns other sound down, the app's own replies included. Ask for
            // the least of that.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false, duckingLevel: .min)
        }
        #endif
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioMonitorError.noMicrophone }
        let sampleRate = format.sampleRate
        try Self.installMeter(on: input, format: format) { [weak self] power, bands, samples in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.ingest(
                    power: power, bands: bands, samples: samples, sampleRate: sampleRate,
                    at: ProcessInfo.processInfo.systemUptime)
            }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
        cancelsEcho = cancellingEcho
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        // Stopping mid-sentence still sends what was said.
        let unfinished = detector.finish()
        let announced = announcedSpeech
        announcedSpeech = false
        if let unfinished, shouldCapture() {
            onUtterance?(unfinished)
        } else if announced {
            onSpeechAbandoned?()
        }
        spectrum = [Float](repeating: 0, count: Spectrum.bandCount)
        smoothedBands = spectrum
        level = 0
    }

    private func refreshRoute() {
        let route = AudioRoute.current()
        micSource = route.mic
        speakerOutput = route.speaker
    }

    /// Records one buffer: its mean-square power into the history, its frequency bands onto the
    /// sound animation, and its samples toward the utterance being spoken.
    func ingest(
        power: Float, bands: [Float] = [], samples: [Float] = [], sampleRate: Double = 0, at time: TimeInterval
    ) {
        var delivered = false
        if !shouldCapture() {
            detector.discard()
        } else if let utterance = detector.ingest(samples: samples, power: power, sampleRate: sampleRate) {
            delivered = true
            onUtterance?(utterance)
        }
        if !detector.isHearingSpeech {
            if announcedSpeech, !delivered { onSpeechAbandoned?() }
            announcedSpeech = false
        } else if !announcedSpeech, detector.speechTime >= Self.speechStart {
            announcedSpeech = true
            onSpeechStart?()
        }
        history.append(power: power, at: time)
        let decibels = 10 * log10(max(power, 1e-10))
        // Map -55 dB...-5 dB onto 0...1.
        level = max(0, min(1, (decibels + 55) / 50))
        spectrum = Spectrum.levels(from: bands, smoothed: &smoothedBands)
    }

    /// Installed from a nonisolated context because the tap runs on the audio thread.
    private nonisolated static func installMeter(
        on node: AVAudioNode,
        format: AVAudioFormat,
        report: @escaping @Sendable (_ power: Float, _ bands: [Float], _ samples: [Float]) -> Void
    ) throws {
        // Small buffers keep the animation lively: about 45 updates a second.
        if #available(iOS 27.0, macOS 27.0, tvOS 27.0, watchOS 27.0, visionOS 27.0, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                guard case .float(let channel) = buffer.channelData(0) else { return }
                channel.extracting(first: buffer.frameLength).withUnsafeBufferPointer { samples in
                    measure(samples, report: report)
                }
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                guard let channel = buffer.floatChannelData?[0] else { return }
                measure(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)), report: report)
            }
        }
    }

    /// Reports one buffer's mean-square power, frequency bands and samples.
    private nonisolated static func measure(
        _ samples: UnsafeBufferPointer<Float>,
        report: @Sendable (_ power: Float, _ bands: [Float], _ samples: [Float]) -> Void
    ) {
        guard !samples.isEmpty else { return }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        report(sum / Float(samples.count), Spectrum.magnitudes(of: samples), Array(samples))
    }
}

enum AudioMonitorError: Error, LocalizedError {
    case noMicrophone

    var errorDescription: String? { "No microphone is connected." }
}
