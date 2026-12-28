import SwiftUI
import ParabolicKit

extension [TranscriptItem] {
    /// What the newest finished turn cost, when the harness said.
    var lastTurnCost: Double? {
        for item in reversed() {
            if case .turnEnd(_, let summary) = item, summary.role != .compaction { return summary.costUSD }
        }
        return nil
    }
}

/// How full the agent's context window is: a ring and a percentage, with the tokens and the last
/// turn's cost in its tooltip. Absent until the harness has reported usage.
struct ContextMeter: View {
    let usage: ContextUsage?
    var lastTurnCost: Double?
    /// When the conversation gets compacted.
    var compactionPlan: String?
    var showsLabel = true
    static let ringSize: CGFloat = 13
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    var body: some View {
        if let usage {
            let fraction = usage.fraction
            HStack(spacing: Layout.metadataSpacing) {
                if fraction != nil || !showsLabel {
                    Ring(fraction: fraction, tint: fraction.map(tint) ?? .textSecondary)
                        .frame(width: Self.ringSize, height: Self.ringSize)
                }
                if showsLabel {
                    if let fraction {
                        Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    } else {
                        Text(usage.usedTokens.formatted(.number.notation(.compactName)))
                    }
                }
            }
            .font(chrome.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(theme[fraction.map(tint) ?? .textSecondary])
            .animation(motion.spring, value: fraction)
            .fixedSize()
            .help(tooltip(usage))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Context")
            .accessibilityValue(tooltip(usage))
        }
    }

    /// Quiet until the window is nearly full.
    private func tint(_ fraction: Double) -> ColorToken {
        fraction >= 0.95 ? .errorTint : fraction >= 0.8 ? .statusAwaiting : .textSecondary
    }

    private func tooltip(_ usage: ContextUsage) -> String {
        var lines = [usage.windowTokens.map { "\(usage.usedTokens.formatted()) of \($0.formatted()) tokens used" }
                     ?? "\(usage.usedTokens.formatted()) tokens used"]
        if let cost = lastTurnCost {
            lines.append("Last turn: " + OutputFilter.cost(cost))
        }
        if let compactionPlan { lines.append(compactionPlan) }
        return lines.joined(separator: "\n")
    }

    private struct Ring: View {
        let fraction: Double?
        let tint: ColorToken
        @Environment(\.theme) private var theme
        @AllowedHighlights private var highlights

        var body: some View {
            ZStack {
                Circle().stroke(theme[.cardStroke], lineWidth: 2)
                if let fraction {
                    Circle()
                        .trim(from: 0, to: max(fraction, 0.02))
                        .stroke(tint == .textSecondary ? theme.accentFill(highlights) : AnyShapeStyle(theme[tint]),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
        }
    }
}
