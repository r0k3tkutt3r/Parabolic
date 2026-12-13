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
                           tint: decision == .deny ? .red : .secondary)
        case .expired:
            ApprovalRecord(approval: card.approval, symbol: "minus.circle", label: "Not answered", tint: .secondary)
        }
    }
}

private struct PendingApprovalCard: View {
    let approval: Approval
    let isKeyTarget: Bool

    @Environment(\.respondToApproval) private var respond
    @State private var isExpanded = false

    private let accent = AgentStatus.awaitingApproval.color
    private static let code = Font.system(.callout, design: .monospaced)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if approval.detail != nil {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    header.contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                header
            }
            if isExpanded, let detail = approval.detail {
                MonospacedText(text: detail, maxHeight: 240)
            }
            HStack(spacing: 8) {
                answerButton(.allowOnce, hint: "↩")
                    .buttonStyle(.borderedProminent)
                answerButton(.allowForSession)
                    .buttonStyle(.bordered)
                answerButton(.deny, hint: "⎋")
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
            .tint(accent)
        }
        .padding(10)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.4)))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .foregroundStyle(accent)
                .frame(width: 16)
            Text(approval.tool)
                .fontWeight(.medium)
            Text(approval.summary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(approval.summary)
            Spacer(minLength: 0)
            if approval.detail != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
        }
        .font(Self.code)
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
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(label)
            Text("\(approval.tool)  \(approval.summary)")
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 10)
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
