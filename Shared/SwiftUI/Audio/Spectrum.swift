import Foundation

/// Splits microphone audio into frequency bands for the sound animation, the way a Web Audio
/// analyser with an FFT size of 32 does: sixteen equal bands from 0 Hz to half the sample rate.
enum Spectrum {
    static let bandCount = 16
    private static let size = bandCount * 2

    /// How much of the previous frame each new frame keeps.
    static let smoothing: Float = 0.5
    /// Band strengths from quietest to loudest drawn, in decibels.
    static let decibelRange: ClosedRange<Float> = -100 ... -30

    /// Where each band is drawn, left to right. The low bands, which carry most of a voice, sit
    /// in the middle so the animation swells from its centre.
    static let displayOrder = [15, 10, 8, 9, 6, 5, 2, 1, 0, 4, 3, 7, 11, 12, 13, 14]

    /// The strength of each band, averaged over the samples.
    static func magnitudes(of samples: UnsafeBufferPointer<Float>) -> [Float] {
        var sums = [Float](repeating: 0, count: bandCount)
        let frames = samples.count / size
        guard frames > 0 else { return sums }
        for frame in 0..<frames {
            let start = frame * size
            for band in 0..<bandCount {
                var real: Float = 0
                var imaginary: Float = 0
                for index in 0..<size {
                    let sample = samples[start + index] * window[index]
                    real += sample * cosines[band][index]
                    imaginary -= sample * sines[band][index]
                }
                sums[band] += (real * real + imaginary * imaginary).squareRoot() / Float(size)
            }
        }
        return sums.map { $0 / Float(frames) }
    }

    /// One frame of the animation: each band 0...1, blended with the frame before.
    /// - Parameter smoothed: the running band strengths, updated in place.
    static func levels(from magnitudes: [Float], smoothed: inout [Float]) -> [Float] {
        for band in smoothed.indices where band < magnitudes.count {
            smoothed[band] = smoothing * smoothed[band] + (1 - smoothing) * magnitudes[band]
        }
        let span = decibelRange.upperBound - decibelRange.lowerBound
        return smoothed.map { magnitude in
            let decibels = 20 * log10(max(magnitude, 1e-10))
            return max(0, min(1, (decibels - decibelRange.lowerBound) / span))
        }
    }

    // MARK: Tables

    /// Blackman window, which keeps a loud band from leaking into its neighbours.
    private static let window: [Float] = (0..<size).map { index in
        let phase = 2 * Float.pi * Float(index) / Float(size)
        return 0.42 - 0.5 * cos(phase) + 0.08 * cos(2 * phase)
    }

    private static let cosines: [[Float]] = (0..<bandCount).map { band in
        (0..<size).map { cos(2 * Float.pi * Float(band) * Float($0) / Float(size)) }
    }

    private static let sines: [[Float]] = (0..<bandCount).map { band in
        (0..<size).map { sin(2 * Float.pi * Float(band) * Float($0) / Float(size)) }
    }
}
