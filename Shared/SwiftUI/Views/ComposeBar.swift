import SwiftUI

/// Typed input for the conversation, beside the Listen button.
///
/// Typing stands in for speech until speech-to-text is connected.
struct ComposeBar: View {
    var model: AppModel
    @State private var draft = ""

    var body: some View {
        #if os(watchOS)
        field
            .padding(.horizontal, 4)
        #else
        HStack(spacing: 12) {
            field
                #if os(iOS) || os(macOS) || os(visionOS)
                .textFieldStyle(.roundedBorder)
                #endif
            Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                .labelStyle(.iconOnly)
                .disabled(!canSend)
                #if !os(tvOS)
                .font(.title2)
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.talkativeViolet : Color.secondary)
                #endif
            ListenButton(model: model)
        }
        .padding()
        #endif
    }

    private var field: some View {
        TextField("Message", text: $draft)
            .onSubmit(send)
            .disabled(model.isResponding)
    }

    private var canSend: Bool {
        !model.isResponding && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        Task { await model.send(text) }
    }
}
