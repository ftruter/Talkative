import Foundation
import Testing
@testable import Talkative

@Suite("Sound animation spectrum")
struct SpectrumTests {
    /// A sine wave at the centre of `band`, as the analyser would receive it.
    private func tone(band: Int, amplitude: Float = 1, count: Int = 1024) -> [Float] {
        (0..<count).map { amplitude * sin(2 * Float.pi * Float(band) * Float($0) / 32) }
    }

    private func magnitudes(_ samples: [Float]) -> [Float] {
        samples.withUnsafeBufferPointer(Spectrum.magnitudes)
    }

    @Test("A tone shows up in its own band", arguments: [1, 4, 8, 12, 15])
    func tones(band: Int) throws {
        let result = magnitudes(tone(band: band))
        #expect(result.count == 16)
        let loudest = try #require(result.indices.max { result[$0] < result[$1] })
        #expect(loudest == band)
        // The window keeps it out of bands further away.
        for other in result.indices where abs(other - band) > 2 {
            #expect(result[other] < result[band] / 100)
        }
    }

    @Test("Silence and too few samples give empty bands")
    func silence() {
        #expect(magnitudes([Float](repeating: 0, count: 1024)) == [Float](repeating: 0, count: 16))
        #expect(magnitudes([1, 1, 1]) == [Float](repeating: 0, count: 16))
    }

    @Test("Louder sound gives stronger bands")
    func loudness() {
        #expect(magnitudes(tone(band: 4, amplitude: 0.5))[4] > magnitudes(tone(band: 4, amplitude: 0.05))[4])
    }

    @Test("Levels run from 0 at -100 dB to 1 at -30 dB and stay within range", arguments: [
        (0, 0), (1e-5, 0), (Float(pow(10, -65.0 / 20)), 0.5), (Float(pow(10, -30.0 / 20)), 1), (1, 1),
    ] as [(Float, Float)])
    func mapping(magnitude: Float, expected: Float) {
        // Start already settled on the value, so smoothing does not come into it.
        var smoothed = [Float](repeating: magnitude, count: 16)
        let levels = Spectrum.levels(from: [Float](repeating: magnitude, count: 16), smoothed: &smoothed)
        #expect(abs(levels[0] - expected) < 1e-3)
    }

    @Test("Each frame keeps half of the one before")
    func smoothing() {
        var smoothed = [Float](repeating: 0, count: 16)
        _ = Spectrum.levels(from: [Float](repeating: 1, count: 16), smoothed: &smoothed)
        #expect(smoothed[0] == 0.5)
        _ = Spectrum.levels(from: [Float](repeating: 1, count: 16), smoothed: &smoothed)
        #expect(smoothed[0] == 0.75)
        // A frame with no bands leaves them as they were.
        _ = Spectrum.levels(from: [], smoothed: &smoothed)
        #expect(smoothed[0] == 0.75)
    }

    @Test("Every band is drawn once, with the lowest in the middle")
    func displayOrder() {
        #expect(Spectrum.displayOrder.sorted() == Array(0..<16))
        #expect(Spectrum.displayOrder[8] == 0)
    }
}
