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
                    ForEach(model.llmProviders) { Text($0.name).tag($0) }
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
            Section {
                ForEach(APIKeyProvider.allCases) { APIKeyRow(model: model, provider: $0) }
            } header: {
                Text("API keys")
            } footer: {
                Text("Keys are kept in your iCloud Keychain, so a key entered here reaches your other devices.")
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
    }
}

/// Enters, replaces or removes one provider's API key. A stored key is never shown.
struct APIKeyRow: View {
    var model: AppModel
    let provider: APIKeyProvider
    @State private var draft = ""
    @State private var failure: String?

    private var isStored: Bool { model.providersWithKey.contains(provider) }
    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                #if os(watchOS)
                // No room for a label beside the field, so the field's prompt names the provider.
                SecureField(provider.name, text: $draft, prompt: Text("\(provider.name): \(status)"))
                    .onSubmit(submit)
                    .accessibilityLabel("\(provider.name) API key")
                #else
                Text(provider.name)
                SecureField(provider.name, text: $draft, prompt: Text(status))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .onSubmit(submit)
                    .accessibilityLabel("\(provider.name) API key")
                #endif
                if hasDraft {
                    Button("Save") { store(draft) }
                } else if isStored {
                    Button("Remove \(provider.name) key", systemImage: "trash", role: .destructive) { store("") }
                        .labelStyle(.iconOnly)
                }
            }
            // Without this a form row on iOS treats a tap anywhere as a tap on its button.
            .buttonStyle(.borderless)
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var status: String { isStored ? "Saved" : "Not set" }

    private func submit() {
        if hasDraft { store(draft) }
    }

    private func store(_ key: String) {
        do {
            try model.setKey(key, for: provider)
            draft = ""
            failure = nil
            // A new key may belong to an account with different voices.
            if provider != .anthropic { Task { await model.loadVoices() } }
        } catch {
            failure = error.localizedDescription
        }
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
