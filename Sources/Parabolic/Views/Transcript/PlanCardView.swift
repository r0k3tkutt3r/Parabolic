import SwiftUI
import ParabolicKit

/// A plan the agent proposed: a card with Approve and Keep planning while it waits, and a line that
/// still opens onto the plan once it is decided or lapses.
struct PlanCardView: View {
    let card: PlanCard

    var body: some View {
        switch card.state {
        case .pending:
            PendingPlanCard(plan: card.plan)
        case .decided(let decision):
            RecordedPlan(plan: card.plan, symbol: decision == .approve ? "checkmark.circle" : "pencil.and.list.clipboard",
                         label: decision == .approve ? "Plan approved" : "Kept planning")
        case .expired:
            RecordedPlan(plan: card.plan, symbol: "clock.badge.xmark", label: "Plan not answered")
        }
    }
}

private struct PendingPlanCard: View {
    let plan: ProposedPlan
    @Environment(\.respondToCard) private var respond
    @Environment(\.composerDraft) private var draft
    @Environment(\.theme) private var theme

    var body: some View {
        DecisionCard {
            DecisionHeader(symbol: "list.bullet.clipboard", title: "Proposed plan",
                           line: "This agent starts on the plan once you approve it.")
            ScrollView {
                MarkdownView(text: plan.text)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
            Divider().overlay(theme[.divider])
            DecisionActions {
                Button("Keep planning") {
                    respond.decide(plan.id, .keepPlanning)
                    draft?.focus()
                }
                .help("Stay in plan mode and type feedback")
                Button("Approve") { respond.decide(plan.id, .approve) }
            }
        }
    }
}

private struct RecordedPlan: View {
    let plan: ProposedPlan
    let symbol: String
    let label: String

    var body: some View {
        DecisionRecord(symbol: symbol, label: label, title: title) {
            MarkdownView(text: plan.text)
                .textSelection(.enabled)
        }
    }

    /// The plan's first line, without its heading marks.
    private var title: String {
        let line = plan.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.drop { $0 == "#" || $0 == " " }.description
    }
}
