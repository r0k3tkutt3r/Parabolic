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
    @Environment(\.typography) private var type

    var body: some View {
        let accent = theme[.accent]
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(symbol: "list.bullet.clipboard", size: 28, tint: .accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Proposed plan")
                        .font(type.body.weight(.semibold))
                        .foregroundStyle(theme[.textPrimary])
                    Text("Nothing is changed until you approve it.")
                        .font(type.caption)
                        .foregroundStyle(theme[.textSecondary])
                }
            }
            ScrollView {
                MarkdownView(text: plan.text)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Keep planning") {
                    respond.decide(plan.id, .keepPlanning)
                    draft?.focus()
                }
                .buttonStyle(.bordered)
                .help("Stay in plan mode and type feedback")
                Button("Approve") { respond.decide(plan.id, .approve) }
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
}

private struct RecordedPlan: View {
    let plan: ProposedPlan
    let symbol: String
    let label: String
    @Environment(\.theme) private var theme

    var body: some View {
        DisclosureCard {
            IconTile(symbol: symbol, size: 22)
            Text(label).foregroundStyle(theme[.textSecondary])
            Text(title)
                .foregroundStyle(theme[.textTertiary])
                .lineLimit(1)
        } content: {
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
