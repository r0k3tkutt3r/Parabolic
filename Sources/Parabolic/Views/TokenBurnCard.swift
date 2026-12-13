import SwiftUI
import ParabolicKit

/// Tokens used across every harness, read from their own logs, over a chosen window.
struct TokenBurnCard: View {
    @AppStorage("tokenWindow") private var window = TokenWindow.today
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    private let usage = TokenUsage.shared

    var body: some View {
        let totals = usage.totals(in: window)
        let total = totals.values.reduce(0, +)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Token burn")
                    .font(type.caption.weight(.semibold))
                    .foregroundStyle(theme[.textSecondary])
                Spacer(minLength: 0)
                Text(usage.hasLoaded ? total.formatted(.number.notation(.compactName)) : "…")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(theme[.textPrimary])
                    .contentTransition(.numericText())
                    .help("\(total.formatted()) tokens")
            }
            HStack(spacing: 12) {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    Label((totals[kind] ?? 0).formatted(.number.notation(.compactName)), systemImage: kind.symbol)
                        .font(type.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme[.textTertiary])
                        .help("\(kind.displayName): \((totals[kind] ?? 0).formatted()) tokens")
                }
            }
            Picker("Window", selection: $window) {
                ForEach(TokenWindow.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(12)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous).strokeBorder(theme[.cardStroke]))
        .animation(.default, value: window)
        .task {
            while !Task.isCancelled {
                await usage.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

extension TokenWindow {
    var label: String {
        switch self {
        case .today: "Today"
        case .week: "7 days"
        case .month: "30 days"
        case .all: "All"
        }
    }
}
