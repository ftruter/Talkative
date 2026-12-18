import SwiftUI

/// The scrolling conversation, which follows the newest message.
struct ConversationView: View {
    var messages: [Message]
    var isResponding = false

    var body: some View {
        if messages.isEmpty && !isResponding {
            emptyState
                // Without this the empty state takes only the room it needs on visionOS, and the
                // panels above and below it drift to the middle of the window.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { message in
                            MessageBubble(message: message)
                                .id(message.id)
                        }
                        if isResponding {
                            ProgressView()
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                                .id(Self.progressID)
                                .accessibilityLabel("Waiting for a reply")
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
                .clipped()
                .onChange(of: messages.count) {
                    withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
                }
                .onChange(of: isResponding) {
                    if isResponding { withAnimation { proxy.scrollTo(Self.progressID, anchor: .bottom) } }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        #if os(watchOS)
        // The full empty state is taller than the room the watch has for the conversation.
        Text("Speak or type a message.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        #else
        ContentUnavailableView(
            "No conversation yet",
            systemImage: "bubble.left.and.bubble.right",
            description: Text("Tap Listen and speak, or type a message."))
        #endif
    }

    private static let progressID = "progress"
}

private struct MessageBubble: View {
    var message: Message

    private var isUser: Bool { message.role == .user }

    /// How far a bubble stops short of the opposite edge.
    #if os(watchOS)
    private static let inset: CGFloat = 8
    #else
    private static let inset: CGFloat = 32
    #endif

    var body: some View {
        if message.role == .notice {
            Label(message.text, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        } else {
            bubble
        }
    }

    private var bubble: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            Text(isUser ? "You" : message.author ?? "Assistant")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(message.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(isUser ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .background(
                    isUser ? AnyShapeStyle(LinearGradient.talkative) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: 18))
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .padding(isUser ? .leading : .trailing, Self.inset)
        #if os(tvOS)
        .focusable()  // lets the remote scroll through the conversation
        #endif
    }
}

#if DEBUG
#Preview {
    ConversationView(messages: AppModel.sampleMessages, isResponding: true)
}
#endif
