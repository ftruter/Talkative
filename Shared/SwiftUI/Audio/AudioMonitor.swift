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
    @ObservationIgnored private var detector = UtteranceDetector()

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
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                problem = "No microphone is connected."
                return
            }
            let sampleRate = format.sampleRate
            Self.installMeter(on: input, format: format) { [weak self] power, bands, samples in
                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    self.ingest(
                        power: power, bands: bands, samples: samples, sampleRate: sampleRate,
                        at: ProcessInfo.processInfo.systemUptime)
                }
            }
            engine.prepare()
            try engine.start()
            isRunning = true
        } catch {
            engine.inputNode.removeTap(onBus: 0)
            problem = error.localizedDescription
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        // Stopping mid-sentence still sends what was said.
        let unfinished = detector.finish()
        if let unfinished, shouldCapture() { onUtterance?(unfinished) }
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
        if !shouldCapture() {
            detector.discard()
        } else if let utterance = detector.ingest(samples: samples, power: power, sampleRate: sampleRate) {
            onUtterance?(utterance)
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
    ) {
        // Small buffers keep the animation lively: about 45 updates a second.
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for index in 0..<count {
                sum += samples[index] * samples[index]
            }
            let buffer = UnsafeBufferPointer(start: samples, count: count)
            report(sum / Float(count), Spectrum.magnitudes(of: buffer), Array(buffer))
        }
    }
}
