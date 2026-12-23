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

struct ApprovalCardView: View {
    let card: ApprovalCard
    /// Chosen with Return from the message box: the card holds the keyboard, and Return and Escape answer it.
    let isKeyTarget: Bool

    var body: some View {
        switch card.state {
        case .pending:
            PendingApprovalCard(approval: card.approval, isKeyTarget: isKeyTarget)
                .requestKeyTarget(isKeyTarget, row: card.id)
        case .decided(let decision):
            RecordedApproval(approval: card.approval, label: decision.recordLabel,
                             tint: decision == .deny ? .errorTint : nil,
                             grant: decision == .allowForSession ? card.approval.grant : nil)
        case .expired:
            RecordedApproval(approval: card.approval, label: "Not answered")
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
            DecisionHeader(symbol: approval.kind.symbol, title: "\(approval.tool) needs your permission",
                           line: approval.waitingLine)
            ApprovalRequest(text: approval.request, maxHeight: 180)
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
                PlainLinkText(grant.isBroad ? "Broad grant. \(grant.words)" : grant.words)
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
        .help(isKeyTarget && hint != nil ? "The key answers while this card is selected" : "")
    }
}

private struct RecordedApproval: View {
    let approval: Approval
    let label: String
    var tint: ColorToken?
    var grant: Grant?
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        DecisionRecord(symbol: approval.kind.symbol, label: label, title: "\(approval.tool)  \(approval.summary)", tint: tint) {
            ApprovalRequest(text: approval.request, maxHeight: 360)
            if let note = approval.note {
                ApprovalNote(text: note)
            }
            if let grant {
                PlainLinkText("Granted: \(grant.words)")
                    .font(chrome.status)
                    .foregroundStyle(theme[.textPrimary])
                    .textSelection(.enabled)
            }
        }
    }
}

/// Match MonospacedText's display limit and scrolling for long commands.
private struct ApprovalRequest: View {
    let text: String
    let maxHeight: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        let limit = 64_000
        let shown = text.utf8.count > limit ? String(text.prefix(limit)) + "\n… truncated" : text
        let label = PlainLinkText(shown)
            .font(type.codeSmall)
            .foregroundStyle(theme[.textPrimary])
            .lineSpacing(2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .vertical) {
            label
            ScrollView { label }
        }
        .frame(maxHeight: maxHeight)
    }
}

/// The agent's description of the request, or the harness's reason for asking.
private struct ApprovalNote: View {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        PlainLinkText(text)
            .font(chrome.status)
            .foregroundStyle(theme[.textSecondary])
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

private extension ApprovalDecision {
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
