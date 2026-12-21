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
            RecordedApproval(approval: card.approval, symbol: decision.symbol, label: decision.recordLabel,
                             tint: decision == .deny ? .errorTint : nil,
                             grant: decision == .allowForSession ? card.approval.grant : nil)
        case .expired:
            RecordedApproval(approval: card.approval, symbol: "clock.badge.xmark", label: "Not answered")
        }
    }
}

private struct PendingApprovalCard: View {
    let approval: Approval
    let isKeyTarget: Bool

    @Environment(\.respondToApproval) private var respond
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        DecisionCard {
            DecisionHeader(symbol: "hand.raised.fill", title: "\(approval.tool) needs your permission",
                           line: approval.waitingLine)
            MonospacedText(text: approval.request, maxHeight: 180)
                .padding(10)
                .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
            if let note = approval.note {
                ApprovalNote(text: note)
            }
            Divider().overlay(theme[.divider])
            DecisionActions {
                answerButton(.deny, hint: "⎋")
                answerButton(.allowOnce, hint: "↩")
            }
            if let grant = approval.grant {
                sessionChoice(grant)
            }
        }
    }

    /// Kept apart from the one-time answers, with what it would grant right under it.
    private func sessionChoice(_ grant: Grant) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            answerButton(.allowForSession)
                .font(chrome.status)
                .buttonStyle(.bordered)
                .controlSize(.small)
                // Its own width: stretched across the card it would read as the main answer.
                .fixedSize()
                .accessibilityHint(grant.words)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if grant.isBroad {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityHidden(true)
                }
                Text(grant.isBroad ? "Broad grant. \(grant.words)" : grant.words)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .font(chrome.status)
            .foregroundStyle(theme[.textSecondary])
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
            .frame(maxWidth: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .help(isKeyTarget && hint != nil ? "Also answers from the keyboard while the message box is empty" : "")
    }
}

private struct RecordedApproval: View {
    let approval: Approval
    let symbol: String
    let label: String
    var tint: ColorToken?
    var grant: Grant?
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        DecisionRecord(symbol: symbol, label: label, title: "\(approval.tool)  \(approval.summary)", tint: tint) {
            MonospacedText(text: approval.request, maxHeight: 360)
            if let note = approval.note {
                ApprovalNote(text: note)
            }
            if let grant {
                Text("Granted: \(grant.words)")
                    .font(chrome.status)
                    .foregroundStyle(theme[.textPrimary])
                    .textSelection(.enabled)
            }
        }
    }
}

/// The agent's description of the request, or the harness's reason for asking.
private struct ApprovalNote: View {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(text)
            .font(chrome.status)
            .foregroundStyle(theme[.textSecondary])
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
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
