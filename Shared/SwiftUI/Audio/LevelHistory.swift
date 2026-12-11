import Foundation

/// Up to an hour of microphone power readings, used for the noise and signal-to-noise tools.
struct LevelHistory: Sendable {
    static let maxSeconds: TimeInterval = 3600

    struct Summary: Sendable, Equatable {
        /// How much audio the figures cover; less than requested when less has been captured.
        var seconds: TimeInterval
        /// Average level of the background (non-speech) frames, in dBFS.
        var noiseDBFS: Double
        /// Average level of the speech frames in dBFS, or nil if nothing rose above the background.
        var signalDBFS: Double?

        var signalToNoiseDB: Double? { signalDBFS.map { $0 - noiseDBFS } }
    }

    private struct Sample: Sendable {
        var time: TimeInterval
        var power: Float  // mean square of the samples, 0...1
    }

    /// Frames this far above the noise floor count as signal.
    private static let signalMargin = 10.0
    private static let silence = 1e-10

    private var samples: [Sample] = []

    var isEmpty: Bool { samples.isEmpty }

    mutating func append(power: Float, at time: TimeInterval) {
        samples.append(Sample(time: time, power: power))
        // Trim in batches so appending stays cheap.
        if let first = samples.first, time - first.time > Self.maxSeconds + 60 {
            let cutoff = time - Self.maxSeconds
            samples.removeFirst(samples.prefix { $0.time < cutoff }.count)
        }
    }

    /// Statistics for the most recent `seconds` of captured audio (at most an hour), or nil if there is none.
    ///
    /// The noise floor is the 10th percentile frame level. Frames within 10 dB of it are noise;
    /// louder frames are signal. Levels are averaged as power, then expressed in dB.
    func summary(overLast seconds: TimeInterval) -> Summary? {
        guard let last = samples.last, let first = samples.first else { return nil }
        let span = min(max(seconds, 0), Self.maxSeconds)
        let window = samples.drop { $0.time <= last.time - span }
        guard !window.isEmpty else { return nil }

        let powers = window.map { max(Double($0.power), Self.silence) }
        let sorted = powers.sorted()
        let floorPower = sorted[min(sorted.count - 1, sorted.count / 10)]
        let threshold = floorPower * pow(10, Self.signalMargin / 10)

        let noise = powers.filter { $0 <= threshold }
        let signal = powers.filter { $0 > threshold }
        func decibels(_ values: [Double]) -> Double {
            10 * log10(values.reduce(0, +) / Double(values.count))
        }

        let frame = samples.count > 1 ? (last.time - first.time) / Double(samples.count - 1) : 0
        let covered = min(span, last.time - (window.first?.time ?? last.time) + frame)
        return Summary(
            seconds: covered,
            noiseDBFS: decibels(noise),
            signalDBFS: signal.isEmpty ? nil : decibels(signal))
    }
}
