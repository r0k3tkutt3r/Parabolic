import SwiftUI
import ParabolicKit

/// A compaction at a stopping point the agent marked. It opens to what the agent asked to keep and what it goes on with.
struct CompactionRow: View {
    let compaction: Compaction
    @State private var isExpanded = false
    @Environment(\.revealed) private var revealed
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                    HStack(spacing: 8) {
                        if compaction.failure == nil {
                            CompactionGauge(share: share, isRunning: compaction.outcome == .running)
                        } else {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme[.errorTint])
                                .accessibilityHidden(true)
                        }
                        Text(compaction.title)
                            .monospacedDigit()
                            .contentTransition(.opacity)
                        DisclosureChevron(isExpanded: isExpanded)
                    }
                    .font(type.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .fixedSize()
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Shown" : "Hidden")
            .help(isExpanded ? "Hide the agent's notes" : "Show the agent's notes")
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if let failure = compaction.failure { section("What went wrong", failure) }
                    section("Kept", compaction.notes.keep)
                    if let next = compaction.notes.next { section("Next step", next) }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
                .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
        .animation(motion.spring, value: compaction)
        .opensWhenRevealed(revealed?.matchRequest, $isExpanded)
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(type.caption.weight(.semibold))
                .foregroundStyle(theme[.textSecondary])
            Text(text)
                .font(type.secondary)
                .lineSpacing(type.bodyLineSpacing)
                .foregroundStyle(theme[.textPrimary])
                .textSelection(.enabled)
        }
    }

    /// How much of the conversation is left.
    private var share: Double {
        guard compaction.outcome == .done, let after = compaction.after, compaction.before > 0 else { return 1 }
        return min(Double(after) / Double(compaction.before), 1)
    }
}

/// The conversation's size, shrinking to what the compaction left of it.
private struct CompactionGauge: View {
    let share: Double
    let isRunning: Bool
    private static let width: CGFloat = 36
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @AllowedHighlights private var highlights

    var body: some View {
        Capsule()
            .fill(theme[.cardStroke])
            .frame(width: Self.width, height: 4)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(theme.accentFill(highlights))
                    .frame(width: max(Self.width * share, 4))
                    .phaseAnimator(isRunning && !motion.reduced ? [1, 0.55] : [1]) { bar, scale in
                        bar.scaleEffect(x: scale, anchor: .leading)
                    } animation: { _ in .easeInOut(duration: 0.9) }
            }
            .accessibilityHidden(true)
    }
}

#Preview("Compactions") {
    let notes = CompactionNotes(keep: "The parser lives in Sources/Parser.swift. Tests pass.", next: "Write the printer.")
    VStack(spacing: 20) {
        CompactionRow(compaction: Compaction(id: "a", notes: notes, before: 312_000, outcome: .running))
        CompactionRow(compaction: Compaction(id: "b", notes: notes, before: 312_000, after: 36_000, outcome: .done))
        CompactionRow(compaction: Compaction(id: "c", notes: notes, before: 312_000, outcome: .failed("API Error: 500")))
    }
    .padding(40)
    .frame(width: 700)
}
