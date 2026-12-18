import Foundation

/// A stretch of speech picked out of the microphone input: one channel of samples.
struct Utterance: Sendable, Equatable {
    var samples: [Float]
    var sampleRate: Double

    var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / sampleRate : 0
    }
}

/// Finds where the user starts and stops speaking, from the loudness of each microphone buffer.
///
/// Sound counts as speech when it is well above the background, which is tracked as the quietest
/// level heard lately. An utterance ends at a pause, and comes with a little quiet on either side
/// so that soft first and last syllables are not cut off.
struct UtteranceDetector {
    /// How far above the background sound must be to count as speech, in decibels.
    static let margin: Float = 12
    /// The speech threshold never leaves this range, however quiet or noisy the room.
    static let thresholdRange: ClosedRange<Float> = -50 ... -20
    /// The background estimate drops at once to anything quieter and creeps up, in decibels a
    /// second, toward anything louder. So it settles on steady noise but not on speech, which pauses.
    static let backgroundRise: Float = 2
    /// Sound must stay loud this long to start an utterance, which ignores clicks.
    static let onset: TimeInterval = 0.08
    /// A pause this long ends the utterance.
    static let pause: TimeInterval = 0.9
    /// Quiet kept before and after the speech.
    static let padding: TimeInterval = 0.3
    /// Utterances with less loud sound than this are dropped as noise.
    static let minimumSpeech: TimeInterval = 0.25
    /// Longer speech is cut here, so a noisy room cannot hold an utterance open for ever.
    static let maximumLength: TimeInterval = 30

    private var background: Float?
    private var sampleRate: Double = 0
    /// The most recent buffers while waiting for speech.
    private var recent: [[Float]] = []
    private var loudRun: TimeInterval = 0
    private var collected: [Float]?
    private var loudTime: TimeInterval = 0
    private var quietTime: TimeInterval = 0

    /// True from the start of an utterance until it ends.
    var isHearingSpeech: Bool { collected != nil }
    /// How much loud sound the utterance in progress holds so far.
    var speechTime: TimeInterval { collected == nil ? 0 : loudTime }

    /// Takes one buffer and its mean-square power. Returns the utterance this buffer completes.
    mutating func ingest(samples: [Float], power: Float, sampleRate: Double) -> Utterance? {
        guard sampleRate > 0, !samples.isEmpty else { return nil }
        if sampleRate != self.sampleRate {
            discard()
            self.sampleRate = sampleRate
        }
        let duration = Double(samples.count) / sampleRate
        let decibels = 10 * log10(max(power, 1e-10))
        let level = min(decibels, (background ?? decibels) + Self.backgroundRise * Float(duration))
        background = level
        let threshold = min(max(level + Self.margin, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        let isLoud = decibels > threshold

        guard collected != nil else {
            recent.append(samples)
            loudRun = isLoud ? loudRun + duration : 0
            if loudRun >= Self.onset {
                collected = recent.flatMap { $0 }
                loudTime = loudRun
                quietTime = 0
                recent = []
                loudRun = 0
            } else {
                // Keep just enough to cover the padding and the onset.
                let limit = Int((Self.padding + Self.onset) * sampleRate)
                var kept = recent.reduce(0) { $0 + $1.count }
                while let first = recent.first, kept - first.count >= limit {
                    kept -= first.count
                    recent.removeFirst()
                }
            }
            return nil
        }

        collected?.append(contentsOf: samples)
        if isLoud {
            loudTime += duration
            quietTime = 0
        } else {
            quietTime += duration
        }
        let length = Double(collected?.count ?? 0) / sampleRate
        return quietTime >= Self.pause || length >= Self.maximumLength ? finish() : nil
    }

    /// Ends the utterance in progress, if there is one worth keeping.
    mutating func finish() -> Utterance? {
        defer { discard() }
        guard var samples = collected, loudTime >= Self.minimumSpeech else { return nil }
        let excess = Int((quietTime - Self.padding) * sampleRate)
        if excess > 0 { samples.removeLast(min(excess, samples.count)) }
        return Utterance(samples: samples, sampleRate: sampleRate)
    }

    /// Forgets any speech in progress. The background estimate is kept.
    mutating func discard() {
        recent = []
        loudRun = 0
        collected = nil
        loudTime = 0
        quietTime = 0
    }
}
