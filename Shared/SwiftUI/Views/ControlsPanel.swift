import SwiftUI

/// Provider, voice, language and speed controls.
struct ControlsPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            #if os(watchOS)
            Section("Audio") {
                AudioRouteLabels(audio: model.audio)
            }
            #endif
            Section("Voice provider") {
                Picker("Voice provider", selection: $model.voiceProvider) {
                    ForEach(VoiceProvider.allCases) { Text($0.name).tag($0) }
                }
                .segmentedWhereAvailable()
            }
            Section("LLM provider") {
                Picker("LLM provider", selection: $model.llmProvider) {
                    ForEach(LLMProvider.allCases) { Text($0.name).tag($0) }
                }
                .segmentedWhereAvailable()
            }
            Section("Speech") {
                Picker("TTS voice", selection: $model.voice) {
                    ForEach(model.voices) { Text($0.name).tag($0) }
                }
                .menuWhereAvailable("TTS voice")
                Picker("STT language", selection: $model.language) {
                    ForEach(STTLanguage.all) { Text($0.name).tag($0) }
                }
                .menuWhereAvailable("STT language")
                SpeedControl(speed: $model.speed)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #elseif os(visionOS)
        // Beside the conversation there is no title bar above the form, and its first heading
        // would touch the top edge of the window.
        .contentMargins(.top, 24, for: .scrollContent)
        #endif
    }
}

/// Speaker speed: a slider where the platform has one, step buttons on tvOS.
struct SpeedControl: View {
    @Binding var speed: Double

    private var label: String {
        speed.formatted(.number.precision(.fractionLength(1))) + "×"
    }

    var body: some View {
        #if os(tvOS)
        LabeledContent("Speaker speed") {
            HStack(spacing: 24) {
                Button("Slower", systemImage: "minus") { step(-1) }
                    .disabled(speed <= AppModel.speedRange.lowerBound)
                Text(label).monospacedDigit()
                Button("Faster", systemImage: "plus") { step(1) }
                    .disabled(speed >= AppModel.speedRange.upperBound)
            }
            .labelStyle(.iconOnly)
        }
        #else
        VStack(alignment: .leading) {
            LabeledContent("Speaker speed") {
                Text(label).monospacedDigit()
            }
            Slider(value: $speed, in: AppModel.speedRange, step: AppModel.speedStep) {
                Text("Speaker speed")
            } minimumValueLabel: {
                Image(systemName: "tortoise")
            } maximumValueLabel: {
                Image(systemName: "hare")
            }
            .labelsHidden()
        }
        #endif
    }

    private func step(_ direction: Double) {
        let stepped = (speed + direction * AppModel.speedStep) / AppModel.speedStep
        speed = min(max(stepped.rounded() * AppModel.speedStep, AppModel.speedRange.lowerBound),
                    AppModel.speedRange.upperBound)
    }
}

private extension View {
    /// Segmented control everywhere except watchOS, which has none.
    @ViewBuilder
    func segmentedWhereAvailable() -> some View {
        #if os(watchOS)
        self
        #else
        self.pickerStyle(.segmented).labelsHidden()
        #endif
    }

    /// Drop-down menu everywhere except watchOS, which pushes a list instead.
    @ViewBuilder
    func menuWhereAvailable(_ title: LocalizedStringKey) -> some View {
        #if os(watchOS)
        self
        #elseif os(tvOS)
        // tvOS menu pickers show only the current value, so label the row explicitly.
        LabeledContent(title) { self.pickerStyle(.menu).labelsHidden() }
        #else
        self.pickerStyle(.menu)
        #endif
    }
}

#if DEBUG
#Preview {
    ControlsPanel(model: .sample)
}
#endif
