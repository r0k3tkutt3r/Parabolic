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
            CardRecordLine(symbol: decision.symbol, label: decision.recordLabel, detail: card.approval.recordDetail,
                           tint: decision == .deny ? .errorTint : nil)
        case .expired:
            CardRecordLine(symbol: "clock.badge.xmark", label: "Not answered", detail: card.approval.recordDetail)
        }
    }
}

private struct PendingApprovalCard: View {
    let approval: Approval
    let isKeyTarget: Bool

    @Environment(\.respondToApproval) private var respond
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        let accent = theme[.approvalTint]
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: "hand.raised.fill", size: 28, tint: .approvalTint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(approval.tool) needs your permission")
                        .font(type.body.weight(.semibold))
                        .foregroundStyle(theme[.textPrimary])
                    Text("Nothing runs until you answer.")
                        .font(type.caption)
                        .foregroundStyle(theme[.textSecondary])
                }
            }
            MonospacedText(text: approval.detail ?? approval.summary, maxHeight: 180)
                .padding(10)
                .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                answerButton(.deny, hint: "⎋")
                    .buttonStyle(.bordered)
                answerButton(.allowForSession)
                    .buttonStyle(.bordered)
                answerButton(.allowOnce, hint: "↩")
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
            }
        }
        .padding(14)
        .background(theme[.cardFill], in: shape)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                .fill(accent)
                .frame(width: 3)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(accent.opacity(0.45)))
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

/// What a card collapses to once it is decided or lapses: a step on the tool timeline.
struct CardRecordLine: View {
    let symbol: String
    let label: String
    var detail = ""
    /// Only the error tint changes the tile; any other record stays quiet.
    var tint: ColorToken?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, size: Timeline.tile, tint: tint)
            Text(label)
                .font(type.secondary)
                .foregroundStyle(theme[.textSecondary])
            Text(detail)
                .font(type.codeSmall)
                .foregroundStyle(theme[.textTertiary])
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, Timeline.headerPadding)
        .accessibilityElement(children: .combine)
    }
}

private extension Approval {
    var recordDetail: String { "\(tool)  \(summary)" }
}

private extension ApprovalDecision {
    var symbol: String {
        switch self {
        case .allowOnce, .allowForSession: "checkmark.shield"
        case .deny: "xmark.shield"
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
