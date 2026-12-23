import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The scrolling conversation, which follows the newest message.
struct ConversationView: View {
    var messages: [Message]
    /// True while a reply is awaited and none of it has arrived.
    var isResponding = false

    var body: some View {
        if messages.isEmpty && !isResponding {
            // The frame matters: without it the empty state takes only its own height on
            // visionOS, and the whole column floats in the middle of the window.
            emptyState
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
                .onChange(of: messages.last?.text) {
                    // A reply grows as it arrives; keep its newest words in view.
                    proxy.scrollTo(messages.last?.id, anchor: .bottom)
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
        // The standard empty state is taller than the space above the message field.
        Text("No conversation yet")
            .font(.footnote)
            .foregroundStyle(.secondary)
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
                .copyable(message.text)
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
                .copyable(message.text)
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .padding(isUser ? .leading : .trailing, Self.inset)
        #if os(tvOS)
        .focusable()  // lets the remote scroll through the conversation
        #endif
    }
}

extension View {
    /// Offers a menu with "Copy" on a long press (a secondary click on the Mac), which puts `text`
    /// on the clipboard. Apple TV and Apple Watch have no clipboard, so there the view is left as it is.
    @ViewBuilder
    func copyable(_ text: String) -> some View {
        #if os(iOS) || os(visionOS) || os(macOS)
        contextMenu {
            Button("Copy", systemImage: "document.on.document") { Clipboard.copy(text) }
        }
        #else
        self
        #endif
    }
}

/// The system clipboard, on the platforms that have one.
enum Clipboard {
    static func copy(_ text: String) {
        #if os(iOS) || os(visionOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

#if DEBUG
#Preview {
    ConversationView(messages: AppModel.sampleMessages, isResponding: true)
}
#endif
