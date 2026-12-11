import SwiftUI

/// Live microphone graph with the current audio route underneath.
struct StatusPanel: View {
    var audio: AudioMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MicLevelGraph(levels: audio.levels, isActive: audio.isRunning)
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
            LabeledContent {
                Text(audio.micSource ?? "None")
            } label: {
                Label("Mic source", systemImage: "mic")
            }
            LabeledContent {
                Text(audio.speakerOutput ?? "None")
            } label: {
                Label("Speaker output", systemImage: "speaker.wave.2")
            }
        }
        .font(.callout)
    }
}

/// Scrolling bar graph of recent microphone levels.
struct MicLevelGraph: View {
    var levels: [Float]
    var isActive: Bool

    var body: some View {
        GeometryReader { geometry in
            let spacing = max(1, geometry.size.width / CGFloat(levels.count) * 0.3)
            LinearGradient.talkative
                .mask {
                    HStack(alignment: .center, spacing: spacing) {
                        ForEach(levels.indices, id: \.self) { index in
                            Capsule()
                                .frame(height: max(4, CGFloat(levels[index]) * geometry.size.height))
                                .frame(maxHeight: .infinity)
                        }
                    }
                }
        }
        .opacity(isActive ? 1 : 0.35)
        .animation(.linear(duration: 0.08), value: levels)
        .accessibilityElement()
        .accessibilityLabel("Mic input")
        .accessibilityValue(isActive ? "\(Int((levels.last ?? 0) * 100)) percent" : "Not listening")
    }
}

#if DEBUG
#Preview {
    StatusPanel(audio: AudioMonitor())
        .padding()
}
#endif
