import SwiftUI
import ParabolicKit

/// The user's message: its attachments as chips over a bubble, and, while the agent is between
/// turns, an action to rewind to that message.
struct UserMessageRow: View {
    let id: String
    let text: String
    let attachments: [Attachment]
    @FocusState private var rewindFocused: Bool
    @Environment(\.rewind) private var rewind
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        TrailingShare(fraction: PromptShape.widthFraction(of: text), gutter: rewindSize + Layout.iconSpacing) {
            HStack(alignment: .top, spacing: Layout.iconSpacing) {
                if rewind.isEnabled {
                    rewindButton
                } else {
                    Color.clear.frame(width: rewindSize, height: rewindSize)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .trailing, spacing: Layout.metadataSpacing) {
                    if !attachments.isEmpty { AttachmentRow(attachments: attachments, alignment: .trailing) }
                    if !text.isEmpty {
                        PlainLinkText(text)
                            .font(type.body)
                            .lineSpacing(type.bodyLineSpacing)
                            .foregroundStyle(theme[.userBubbleText])
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(theme[.userBubble], in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
            }
        }
    }

    private let rewindSize: CGFloat = 26

    private var messageLabel: String {
        let excerpt = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if excerpt.isEmpty {
            return attachments.first?.url.lastPathComponent ?? "Message"
        }
        return excerpt.count > 60 ? String(excerpt.prefix(60)) + "…" : excerpt
    }

    private var rewindButton: some View {
        Button {
            rewind.action(id, attachments)
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme[.textSecondary])
                .frame(width: rewindSize, height: rewindSize)
                .background(theme[.cardFill], in: Circle())
                .overlay(Circle().strokeBorder(theme[rewindFocused ? .accent : .cardStroke],
                                               lineWidth: rewindFocused ? 2 : 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focused($rewindFocused)
        .help("Rewind to here: go back to before this message and put it in the message box")
        .accessibilityLabel("Rewind to before message: \(messageLabel)")
    }
}

/// Sets the bubble and its rewind gutter against the trailing edge.
private struct TrailingShare: SwiftUI.Layout {
    let fraction: Double
    let gutter: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(offer(proposal.width))
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: offer(bounds.width))
    }

    private func offer(_ width: CGFloat?) -> ProposedViewSize {
        ProposedViewSize(width: width.map { min($0, $0 * fraction + gutter) }, height: nil)
    }
}
