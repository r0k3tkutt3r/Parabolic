import SwiftUI
import ParabolicKit

/// The sidebar's one row about usage, which opens onto the limit meters and the token count.
struct UsageSection: View {
    let readings: [HarnessKind: UsageReading]
    private static let expandedKey = "usageExpanded"
    /// Saved by hand: a change to `@AppStorage` arrives outside `withAnimation`, so the panel would jump.
    @State private var isExpanded = UserDefaults.standard.bool(forKey: Self.expandedKey)
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion
    @Environment(AppSettings.self) private var settings
    private let tokens = TokenUsage.shared

    var body: some View {
        VStack(spacing: 0) {
            // Resets pass without a new reading.
            TimelineView(.everyMinute) { _ in
                disclosure(UsageSummary(readings: readings,
                                        tokensToday: tokens.totals(in: .today).values.reduce(0, +),
                                        showing: settings.limitDisplay))
            }
            // The clip is on the container, so the cards slide out from behind the row.
            VStack(spacing: 0) {
                if isExpanded {
                    VStack(spacing: 8) {
                        UsageMeter(readings: readings)
                        TokenBurnCard()
                    }
                    .padding(.vertical, 8)
                    .transition(.move(edge: .top))
                }
            }
            .frame(maxWidth: .infinity)
            .clipped()
        }
        .task {
            while !Task.isCancelled {
                await tokens.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func disclosure(_ summary: UsageSummary) -> some View {
        Button {
            // Not `.animation(_:value:)`: the footer and the agent list around this have to move with it.
            withAnimation(motion.spring) { isExpanded.toggle() }
            UserDefaults.standard.set(isExpanded, forKey: Self.expandedKey)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
                Text("Usage")
                Spacer(minLength: 4)
                if summary.isWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme[.statusAwaiting])
                }
                Text(summary.text)
                    .foregroundStyle(theme[summary.isWarning ? .textPrimary : .textTertiary])
                    .lineLimit(1)
            }
            .font(chrome.caption.monospacedDigit())
            .foregroundStyle(theme[.textSecondary])
            .padding(.horizontal, 6)
            .frame(height: 36)
        }
        .buttonStyle(RowButtonStyle())
        .padding(.vertical, 4)
        .help(summary.text)
        .accessibilityLabel(summary.isWarning ? "Usage, near a limit" : "Usage")
        .accessibilityValue("\(summary.text), \(isExpanded ? "expanded" : "collapsed")")
    }
}
