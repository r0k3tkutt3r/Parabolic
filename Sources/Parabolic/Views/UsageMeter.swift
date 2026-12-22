import SwiftUI
import ParabolicKit

/// How much of each account's usage limits is gone, and when each one resets.
struct UsageMeter: View {
    let readings: [HarnessKind: UsageReading]
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        // Ages and resets pass without a new reading.
        TimelineView(.everyMinute) { _ in
            let now = Date.now
            VStack(alignment: .leading, spacing: 10) {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: 6) {
                        header(kind, now: now)
                        ForEach(readings[kind]?.windows ?? [], id: \.name) { WindowRow(window: $0, now: now) }
                    }
                }
            }
        }
        .padding(12)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous).strokeBorder(theme[.cardStroke]))
    }

    private func header(_ kind: HarnessKind, now: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label { Text(kind.displayName) } icon: { HarnessLogo(kind: kind) }
                .font(chrome.caption.weight(.semibold))
                .foregroundStyle(theme[.textSecondary])
            Spacer(minLength: 0)
            Text(readings[kind].map { age(of: $0, now: now) } ?? "No reading yet")
                .font(chrome.caption)
                .foregroundStyle(theme[.textTertiary])
                .help(readings[kind].map { "Last reported \($0.readAt.formatted(date: .abbreviated, time: .shortened))" }
                      ?? "Shows once \(kind.displayName) reports this account's limits.")
        }
        .lineLimit(1)
    }

    private func age(of reading: UsageReading, now: Date) -> String {
        guard now.timeIntervalSince(reading.readAt) >= 60 else { return "Just now" }
        let format = Date.AnchoredRelativeFormatStyle(anchor: reading.readAt, presentation: .numeric, unitsStyle: .abbreviated)
        return format.format(now)
    }
}

/// A provider's mark, in the label's own color and sized to its caption text.
struct HarnessLogo: View {
    let kind: HarnessKind
    @Environment(\.chrome) private var chrome

    var body: some View {
        Image(decorative: kind.logo)
            .resizable()
            .scaledToFit()
            .frame(width: chrome.captionSize, height: chrome.captionSize)
    }
}

private struct WindowRow: View {
    let window: RateLimitWindow
    let now: Date
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let display = settings.limitDisplay
        // The number and the bar follow the setting; the warning goes by what's used either way.
        let shown = window.used(at: now).map(display.share(ofUsed:))
        let isHigh = window.isNearLimit(at: now)
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(window.title)
                    .foregroundStyle(theme[.textPrimary])
                Text(resets)
                    .foregroundStyle(theme[.textTertiary])
                Spacer(minLength: 0)
                if isHigh { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.statusAwaiting]) }
                Text(display == .used
                     ? shown.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? window.usageText(at: now, as: display)
                     : window.usageText(at: now, as: display))
                    .fontWeight(.medium)
                    .foregroundStyle(theme[shown == nil ? .textSecondary : isHigh ? .statusAwaiting : .textPrimary])
            }
            .font(chrome.caption.monospacedDigit())
            .lineLimit(1)
            Capsule()
                .fill(theme[.cardStroke])
                .overlay(alignment: .leading) {
                    GeometryReader { bar in
                        Capsule()
                            .fill(theme[isHigh ? .statusAwaiting : .accent])
                            .frame(width: bar.size.width * min(max(shown ?? 0, 0), 1))
                    }
                }
                .frame(height: 3)
                .animation(motion.spring, value: shown)
        }
        .help(window.resetsAt.map { "Resets \($0.formatted(date: .complete, time: .shortened))" } ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(window.title) limit")
        .accessibilityValue([window.usageText(at: now, as: display), resets].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var resets: String { window.resetText(at: now) ?? "" }
}

#Preview("Usage limits") {
    let now = Date.now
    UsageMeter(readings: [
        .claude: UsageReading(windows: [
            RateLimitWindow(name: "a", title: "5-hour", utilization: 0.86, resetsAt: now + 3600, isLimited: false),
            RateLimitWindow(name: "b", title: "Weekly", utilization: 0.46, resetsAt: now + 3 * 86400, isLimited: false),
        ], readAt: now - 400),
    ])
    .padding()
    .frame(width: 260)
    .environment(AppSettings())
}
