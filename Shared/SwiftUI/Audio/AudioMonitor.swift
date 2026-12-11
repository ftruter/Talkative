import AVFoundation
import Observation

/// Tracks the current microphone and speaker, and meters the microphone while listening.
@MainActor
@Observable
final class AudioMonitor {
    static let barCount = 40

    private(set) var micSource: String?
    private(set) var speakerOutput: String?
    /// Recent input levels, oldest first, each 0...1.
    private(set) var levels = [Float](repeating: 0, count: barCount)
    private(set) var isRunning = false
    /// Microphone power over the last hour of listening, for the noise tools.
    private(set) var history = LevelHistory()
    /// Why listening could not start, if it could not.
    private(set) var problem: String?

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
            Self.installMeter(on: input, format: format) { [weak self] power in
                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    self.ingest(power: power, at: ProcessInfo.processInfo.systemUptime)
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
        levels = [Float](repeating: 0, count: Self.barCount)
    }

    private func refreshRoute() {
        let route = AudioRoute.current()
        micSource = route.mic
        speakerOutput = route.speaker
    }

    /// Records one buffer's mean-square power: into the history, and onto the graph.
    func ingest(power: Float, at time: TimeInterval) {
        history.append(power: power, at: time)
        let decibels = 10 * log10(max(power, 1e-10))
        // Map -55 dB...-5 dB onto 0...1.
        levels.removeFirst()
        levels.append(max(0, min(1, (decibels + 55) / 50)))
    }

    /// Installed from a nonisolated context because the tap runs on the audio thread.
    private nonisolated static func installMeter(
        on node: AVAudioNode,
        format: AVAudioFormat,
        report: @escaping @Sendable (Float) -> Void
    ) {
        node.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for index in 0..<count {
                sum += samples[index] * samples[index]
            }
            report(sum / Float(count))
        }
    }
}
