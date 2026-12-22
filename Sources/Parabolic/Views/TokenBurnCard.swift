import SwiftUI
import ParabolicKit

/// Tokens used across every harness, read from their own logs, over a chosen window.
struct TokenBurnCard: View {
    @AppStorage("tokenWindow") private var window = TokenWindow.today
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    private let usage = TokenUsage.shared

    var body: some View {
        let totals = usage.totals(in: window)
        let total = totals.values.reduce(0, +)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Token burn")
                    .font(chrome.caption.weight(.semibold))
                    .foregroundStyle(theme[.textSecondary])
                Spacer(minLength: 0)
                Text(usage.hasLoaded ? total.formatted(.number.notation(.compactName)) : "…")
                    .font(chrome.groupTitle)
                    .monospacedDigit()
                    .foregroundStyle(theme[.textPrimary])
                    .contentTransition(.numericText())
                    .help("\(total.formatted()) tokens")
            }
            HStack(spacing: 12) {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    Label {
                        Text((totals[kind] ?? 0).formatted(.number.notation(.compactName)))
                    } icon: {
                        HarnessLogo(kind: kind)
                    }
                        .font(chrome.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme[.textTertiary])
                        .help("\(kind.displayName): \((totals[kind] ?? 0).formatted()) tokens")
                }
            }
            // With nothing counted, ever, there is no window worth choosing.
            if usage.totals(in: .all).values.contains(where: { $0 > 0 }) {
                Picker("Window", selection: $window) {
                    ForEach(TokenWindow.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous).strokeBorder(theme[.cardStroke]))
        .animation(.default, value: window)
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
