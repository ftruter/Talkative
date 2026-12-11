import Foundation
import Testing
@testable import Talkative

@Suite("Level history")
struct LevelHistoryTests {
    /// Mean-square power for a level in dBFS.
    private func power(_ decibels: Double) -> Float {
        Float(pow(10, decibels / 10))
    }

    /// `seconds` of audio at 20 frames a second, with the level chosen per frame time.
    private func history(seconds: Double, level: (Double) -> Double) -> LevelHistory {
        var history = LevelHistory()
        for frame in 0..<Int(seconds * 20) {
            let time = Double(frame) / 20
            history.append(power: power(level(time)), at: 1000 + time)
        }
        return history
    }

    @Test("Nothing captured gives no summary")
    func empty() {
        let history = LevelHistory()
        #expect(history.isEmpty)
        #expect(history.summary(overLast: 60) == nil)
    }

    @Test("Steady background is all noise, with no signal")
    func noiseOnly() throws {
        let summary = try #require(history(seconds: 10) { _ in -60 }.summary(overLast: 10))
        #expect(abs(summary.noiseDBFS - -60) < 0.01)
        #expect(summary.signalDBFS == nil)
        #expect(summary.signalToNoiseDB == nil)
    }

    @Test("Speech above the background gives a signal-to-noise ratio")
    func speechAndNoise() throws {
        let history = history(seconds: 20) { $0 >= 10 && $0 < 15 ? -20 : -60 }
        let summary = try #require(history.summary(overLast: 3600))
        #expect(abs(summary.noiseDBFS - -60) < 0.01)
        #expect(abs(try #require(summary.signalDBFS) - -20) < 0.01)
        #expect(abs(try #require(summary.signalToNoiseDB) - 40) < 0.01)
    }

    @Test("Quiet variation within 10 dB of the floor still counts as noise")
    func variationWithinMargin() throws {
        let history = history(seconds: 10) { Int($0 * 20) % 2 == 0 ? -60 : -54 }
        let summary = try #require(history.summary(overLast: 10))
        #expect(summary.signalDBFS == nil)
        #expect(summary.noiseDBFS > -60 && summary.noiseDBFS < -54)
    }

    @Test("A request longer than the conversation covers only what was captured")
    func clampsToCaptured() throws {
        let summary = try #require(history(seconds: 20) { _ in -50 }.summary(overLast: 3600))
        #expect(abs(summary.seconds - 20) < 0.01)
    }

    @Test("A shorter request looks only at the most recent audio", arguments: [1.0, 4.0, 10.0])
    func recentWindow(seconds: Double) throws {
        // Loud for the first 10 s, quiet for the last 10 s.
        let history = history(seconds: 20) { $0 < 10 ? -10 : -60 }
        let summary = try #require(history.summary(overLast: seconds))
        #expect(abs(summary.seconds - seconds) < 0.01)
        #expect(abs(summary.noiseDBFS - -60) < 0.01)
        #expect(summary.signalDBFS == nil)
    }

    @Test("History is capped at an hour")
    func cappedAtAnHour() throws {
        var history = LevelHistory()
        // Two hours at one frame a second: loud first hour, quiet second hour.
        for second in 0..<7200 {
            history.append(power: power(second < 3600 ? -10 : -60), at: Double(second))
        }
        let summary = try #require(history.summary(overLast: 100_000))
        #expect(summary.seconds <= LevelHistory.maxSeconds)
        #expect(abs(summary.noiseDBFS - -60) < 0.01)
        #expect(summary.signalDBFS == nil)
    }

    @Test("Digital silence does not produce infinities")
    func silence() throws {
        let summary = try #require(history(seconds: 2) { _ in -.infinity }.summary(overLast: 2))
        #expect(summary.noiseDBFS.isFinite)
    }
}
