import SwiftUI

/// The scrolling conversation, which follows the newest message.
struct ConversationView: View {
    var messages: [Message]
    var assistantName: String

    var body: some View {
        if messages.isEmpty {
            ContentUnavailableView(
                "No conversation yet",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Start listening and say something."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { message in
                            MessageBubble(message: message, assistantName: assistantName)
                                .id(message.id)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
                .clipped()
                .onChange(of: messages.count) {
                    withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
                }
            }
        }
    }
}

private struct MessageBubble: View {
    var message: Message
    var assistantName: String

    private var isUser: Bool { message.role == .user }

    /// How far a bubble stops short of the opposite edge.
    #if os(watchOS)
    private static let inset: CGFloat = 8
    #else
    private static let inset: CGFloat = 32
    #endif

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            Text(isUser ? "You" : assistantName)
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
    ConversationView(messages: AppModel.sampleMessages, assistantName: "Claude")
}
#endif
