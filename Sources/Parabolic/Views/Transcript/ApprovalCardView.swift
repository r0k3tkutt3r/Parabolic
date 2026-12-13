import SwiftUI
import ParabolicKit

/// How a card's buttons reach `AgentSession.respond`. It lives in the environment, not on the row,
/// so `TranscriptRow`'s `==` compares only the item. Equality is the session's identity: injecting a
/// fresh closure on every body pass must not invalidate the rows that read it.
struct ApprovalResponder: Equatable {
    var key: AgentID?
    var action: @MainActor (ApprovalID, ApprovalDecision) -> Void = { _, _ in }

    @MainActor func callAsFunction(_ id: ApprovalID, _ decision: ApprovalDecision) { action(id, decision) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
}

extension EnvironmentValues {
    @Entry var respondToApproval = ApprovalResponder()
}

extension [TranscriptItem] {
    /// The card the keyboard answers: the newest one still waiting.
    var newestPendingApproval: ApprovalCard? {
        for item in reversed() {
            if case .approval(let card) = item, card.state == .pending { return card }
        }
        return nil
    }
}

struct ApprovalCardView: View {
    let card: ApprovalCard
    /// Whether Return and Escape answer this card (see `ComposerView`).
    let isKeyTarget: Bool

    var body: some View {
        switch card.state {
        case .pending:
            PendingApprovalCard(approval: card.approval, isKeyTarget: isKeyTarget)
        case .decided(let decision):
            ApprovalRecord(approval: card.approval, symbol: decision.symbol, label: decision.recordLabel,
                           tint: decision == .deny ? .errorTint : .textTertiary)
        case .expired:
            ApprovalRecord(approval: card.approval, symbol: "minus.circle", label: "Not answered", tint: .textTertiary)
        }
    }
}

private struct PendingApprovalCard: View {
    let approval: Approval
    let isKeyTarget: Bool

    @Environment(\.respondToApproval) private var respond
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion
    @State private var isExpanded = false

    var body: some View {
        let accent = theme[.approvalTint]
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius + 2, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if approval.detail != nil {
                Button {
                    withAnimation(motion.spring) { isExpanded.toggle() }
                } label: {
                    header.contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                header
            }
            if isExpanded, let detail = approval.detail {
                MonospacedText(text: detail, maxHeight: 240)
                    .padding(10)
                    .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(.opacity)
            }
            HStack(spacing: 8) {
                answerButton(.allowOnce, hint: "↩")
                    .buttonStyle(.borderedProminent)
                answerButton(.allowForSession)
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                answerButton(.deny, hint: "⎋")
                    .buttonStyle(.bordered)
            }
            .tint(accent)
        }
        .padding(12)
        .background(accent.opacity(0.08), in: shape)
        .overlay(shape.strokeBorder(accent.opacity(0.45)))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(theme[.approvalTint])
                .frame(width: 16)
            Text(approval.tool)
                .font(type.secondary.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
            Text(approval.summary)
                .font(type.codeSmall)
                .foregroundStyle(theme[.textSecondary])
                .lineLimit(1)
                .truncationMode(.middle)
                .help(approval.summary)
            Spacer(minLength: 0)
            if approval.detail != nil {
                DisclosureChevron(isExpanded: isExpanded)
            }
        }
    }

    private func answerButton(_ decision: ApprovalDecision, hint: String? = nil) -> some View {
        Button {
            respond(approval.id, decision)
        } label: {
            HStack(spacing: 6) {
                Text(decision.buttonTitle)
                if isKeyTarget, let hint {
                    Text(hint).opacity(0.6)
                }
            }
        }
        .help(isKeyTarget && hint != nil ? "Also answers from the keyboard while the message box is empty" : "")
    }
}

/// What a card collapses to once it is decided or lapses.
private struct ApprovalRecord: View {
    let approval: Approval
    let symbol: String
    let label: String
    let tint: ColorToken
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(theme[tint])
                .frame(width: 16)
            Text(label)
            Text("\(approval.tool)  \(approval.summary)")
                .font(type.codeSmall)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(type.secondary)
        .foregroundStyle(theme[.textTertiary])
        .padding(.horizontal, 11)
    }
}

private extension ApprovalDecision {
    var symbol: String {
        switch self {
        case .allowOnce, .allowForSession: "checkmark.circle"
        case .deny: "xmark.circle"
        }
    }

    var buttonTitle: String {
        switch self {
        case .allowOnce: "Allow once"
        case .allowForSession: "Allow for session"
        case .deny: "Deny"
        }
    }

    var recordLabel: String {
        switch self {
        case .allowOnce: "Allowed once"
        case .allowForSession: "Allowed for this session"
        case .deny: "Denied"
        }
    }
}
