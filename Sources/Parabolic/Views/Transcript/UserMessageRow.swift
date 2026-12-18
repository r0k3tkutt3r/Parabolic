import SwiftUI
import ParabolicKit

/// The user's message: its attachments as chips over a bubble, and, while the agent is between
/// turns, a "Rewind to here" button on hover.
struct UserMessageRow: View {
    let id: String
    let text: String
    let attachments: [Attachment]
    @State private var hovering = false
    @Environment(\.rewind) private var rewind
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty { AttachmentRow(attachments: attachments, alignment: .trailing) }
                if !text.isEmpty {
                    Text(text)
                        .font(type.body)
                        .lineSpacing(type.bodyLineSpacing)
                        .foregroundStyle(theme[.userBubbleText])
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(theme[.userBubble], in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
            .overlay(alignment: .topLeading) {
                if hovering, rewind.isEnabled {
                    // Beside the bubble, outside its frame, so appearing never moves the text.
                    rewindButton
                        .alignmentGuide(.leading) { $0[.trailing] + 10 }
                        .transition(.opacity)
                }
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .animation(motion.spring, value: hovering)
    }

    private var rewindButton: some View {
        Button {
            rewind.action(id, attachments)
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme[.textSecondary])
                .frame(width: 26, height: 26)
                .background(theme[.cardFill], in: Circle())
                .overlay(Circle().strokeBorder(theme[.cardStroke]))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Rewind to here: go back to before this message and put it in the message box")
        .accessibilityLabel("Rewind to here")
    }
}
