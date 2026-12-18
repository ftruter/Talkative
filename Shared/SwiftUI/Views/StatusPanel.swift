import SwiftUI

/// Live sound animation with the current audio route underneath.
struct StatusPanel: View {
    var model: AppModel

    var body: some View {
        let audio = model.audio
        VStack(alignment: .leading, spacing: 12) {
            LiveSound(model: model)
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

/// The sound animation for whatever is being heard: the reply while one is playing, otherwise the
/// microphone. While a reply is being spoken a button to stop it sits beside the animation.
struct LiveSound: View {
    var model: AppModel

    var body: some View {
        HStack(spacing: Self.spacing) {
            if let spoken = model.speechSpectrum {
                SoundBars(spectrum: spoken, level: spoken.max() ?? 0, isActive: true, source: .speech)
            } else {
                SoundBars(spectrum: model.audio.spectrum, level: model.audio.level, isActive: model.audio.isRunning)
            }
            if model.isSpeaking {
                StopSpeakingButton(model: model)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.isSpeaking)
    }

    #if os(watchOS)
    private static let spacing: CGFloat = 6
    #else
    private static let spacing: CGFloat = 16
    #endif
}

/// Shows that a reply is being spoken, and stops it.
struct StopSpeakingButton: View {
    var model: AppModel

    var body: some View {
        Button("Stop speaking", systemImage: "speaker.slash.fill") {
            model.stopSpeaking()
        }
        #if os(watchOS)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(Color.talkativePink)
        #elseif os(tvOS)
        .labelStyle(.titleAndIcon)
        #else
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .tint(.talkativePink)
        .keyboardShortcut(.cancelAction)
        #endif
    }
}

/// The sound animation: a row of thin bars, one per frequency band of the sound, each growing
/// from the centre line and brightening with the strength of its band.
struct SoundBars: View {
    /// Band strengths, lowest frequency first, each 0...1.
    var spectrum: [Float]
    /// The overall level, 0...1.
    var level: Float
    var isActive: Bool
    var source = Source.microphone

    enum Source {
        case microphone, speech
    }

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
        .accessibilityLabel(source == .speech ? "Speech output" : "Mic input")
        .accessibilityValue(isActive ? "\(Int(level * 100)) percent" : "Not listening")
    }
}

#if DEBUG
#Preview {
    StatusPanel(model: .sample)
        .padding()
}
#endif
