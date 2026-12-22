import SwiftUI
import ParabolicKit

/// The sidebar's one row about usage, which opens onto the limit meters and the token count.
struct UsageSection: View {
    let readings: [HarnessKind: UsageReading]
    @AppStorage("usageExpanded") private var isExpanded = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion
    @Environment(AppSettings.self) private var settings
    private let tokens = TokenUsage.shared

    var body: some View {
        VStack(spacing: 8) {
            // Resets pass without a new reading.
            TimelineView(.everyMinute) { _ in
                disclosure(UsageSummary(readings: readings,
                                        tokensToday: tokens.totals(in: .today).values.reduce(0, +),
                                        showing: settings.limitDisplay))
            }
            if isExpanded {
                UsageMeter(readings: readings)
                TokenBurnCard()
            }
        }
        .padding(.bottom, isExpanded ? 8 : 0)
        .animation(motion.spring, value: isExpanded)
        .task {
            while !Task.isCancelled {
                await tokens.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func disclosure(_ summary: UsageSummary) -> some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .imageScale(.small)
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
            .frame(height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(summary.text)
        .accessibilityLabel(summary.isWarning ? "Usage, near a limit" : "Usage")
        .accessibilityValue("\(summary.text), \(isExpanded ? "expanded" : "collapsed")")
    }
}
