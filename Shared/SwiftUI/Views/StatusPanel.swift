import SwiftUI

/// Live sound animation with the current audio route underneath.
struct StatusPanel: View {
    var audio: AudioMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SoundBars(spectrum: audio.spectrum, level: audio.level, isActive: audio.isRunning)
                .frame(height: Self.graphHeight)
            AudioRouteLabels(audio: audio)
            if let problem = audio.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
    }

    #if os(tvOS)
    private static let graphHeight: CGFloat = 120
    #else
    private static let graphHeight: CGFloat = 64
    #endif
}

/// "Mic source" and "Speaker output" information labels.
struct AudioRouteLabels: View {
    var audio: AudioMonitor

    var body: some View {
        Group {
            row("Mic source", systemImage: "mic", value: audio.micSource)
            row("Speaker output", systemImage: "speaker.wave.2", value: audio.speakerOutput)
        }
        .font(.callout)
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, systemImage: String, value: String?) -> some View {
        #if os(watchOS)
        // Side by side, the watch breaks both the label and the device name mid-word.
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
            Text(value ?? "None")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        #else
        LabeledContent {
            Text(value ?? "None")
        } label: {
            Label(title, systemImage: systemImage)
        }
        #endif
    }
}

/// The sound animation: a row of thin bars, one per frequency band of the microphone input,
/// each growing from the centre line and brightening with the strength of its band.
struct SoundBars: View {
    /// Band strengths, lowest frequency first, each 0...1.
    var spectrum: [Float]
    /// The overall input level, 0...1.
    var level: Float
    var isActive: Bool

    /// Bars at rest, before listening starts.
    private static let restingScale: CGFloat = 0.5
    private static let dimmest = 0.25
    private static let barWidth: CGFloat = 3
    private static let widestGap: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let count = CGFloat(Spectrum.displayOrder.count)
            // Narrow screens, such as the watch, close the bars up rather than clip them.
            let gap = min(Self.widestGap, max(2, (geometry.size.width - count * Self.barWidth) / (count - 1)))
            // One gradient across the whole row, showing through the bars.
            LinearGradient.talkative.mask {
                HStack(spacing: gap) {
                    ForEach(Spectrum.displayOrder, id: \.self) { band in
                        let value = CGFloat(band < spectrum.count ? spectrum[band] : 0)
                        Capsule()
                            .frame(width: Self.barWidth)
                            .scaleEffect(y: isActive ? value : Self.restingScale)
                            .opacity(isActive ? max(Self.dimmest, Double(value)) : Self.dimmest)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(.linear(duration: 0.06), value: spectrum)
        .animation(.easeOut(duration: 0.3), value: isActive)
        .accessibilityElement()
        .accessibilityLabel("Mic input")
        .accessibilityValue(isActive ? "\(Int(level * 100)) percent" : "Not listening")
    }
}

#if DEBUG
#Preview {
    StatusPanel(audio: AudioMonitor())
        .padding()
}
#endif
