import SwiftUI
import ParabolicKit

struct TranscriptRow: View, Equatable {
    let item: TranscriptItem
    var isKeyTarget = false

    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isKeyTarget == rhs.isKeyTarget
    }

    var body: some View {
        switch item {
        case .user(_, let text):
            HStack(spacing: 0) {
                Spacer(minLength: 80)
                Text(text)
                    .font(type.body)
                    .lineSpacing(type.bodyLineSpacing)
                    .foregroundStyle(theme[.userBubbleText])
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(theme[.userBubble], in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .padding(.top, 6)
        case .assistant(_, let text, _):
            MarkdownView(text: text)
                .textSelection(.enabled)
        case .reasoning(_, let text, let isStreaming):
            ReasoningRow(text: text, isStreaming: isStreaming)
        case .tool(let card):
            ToolCardView(card: card)
        case .approval(let card):
            ApprovalCardView(card: card, isKeyTarget: isKeyTarget)
        case .turnEnd(_, let summary):
            TurnEndRow(summary: summary)
        case .failure(_, let message):
            DisclosureCard(tint: .errorTint) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme[.errorTint])
                    .frame(width: 16)
                Text("Turn failed").fontWeight(.medium).foregroundStyle(theme[.errorTint])
            } content: {
                MonospacedText(text: message)
            }
        case .unknown(_, let type, let raw):
            DisclosureCard {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(theme[.textTertiary])
                    .frame(width: 16)
                Text("Unknown event").fontWeight(.medium).foregroundStyle(theme[.textPrimary])
                Text(type).foregroundStyle(theme[.textSecondary]).lineLimit(1)
            } content: {
                MonospacedText(text: raw)
            }
        }
    }
}

/// The chevron every expandable row uses, turned by the house spring.
struct DisclosureChevron: View {
    let isExpanded: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(theme[.textTertiary])
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
    }
}

private struct ReasoningRow: View {
    let text: String
    let isStreaming: Bool
    @State private var isExpanded = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                        .symbolEffect(.pulse, isActive: isStreaming && !motion.reduced)
                    Text(isStreaming ? "Thinking…" : "Thought")
                    DisclosureChevron(isExpanded: isExpanded)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded {
                Text(text)
                    .italic()
                    .lineSpacing(type.bodyLineSpacing)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(theme[.quoteBar]).frame(width: 2)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .font(type.secondary)
        .foregroundStyle(theme[.textTertiary])
    }
}

private struct ToolCardView: View {
    let card: ToolCard
    @Environment(\.theme) private var theme

    private var isError: Bool { card.result?.isError == true }
    private var output: String { card.result?.output ?? card.output }

    var body: some View {
        DisclosureCard(tint: isError ? .errorTint : nil) {
            Image(systemName: card.call.symbol)
                .foregroundStyle(theme[isError ? .errorTint : .textSecondary])
                .frame(width: 16)
            Text(card.call.name)
                .fontWeight(.medium)
                .foregroundStyle(theme[.textPrimary])
            Text(card.call.summary)
                .foregroundStyle(theme[.textSecondary])
                .lineLimit(1)
                .truncationMode(.middle)
            if card.isRunning {
                ProgressView().controlSize(.mini)
            }
        } content: {
            if output.isEmpty {
                Text(card.isRunning ? "Running…" : "No output").foregroundStyle(theme[.textTertiary])
            } else {
                MonospacedText(text: output, maxHeight: 260)
            }
        }
    }
}

private struct TurnEndRow: View {
    let summary: TurnSummary
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(theme[.divider]).frame(height: 1)
            Text(parts.joined(separator: "  ·  "))
                .font(type.caption)
                .monospacedDigit()
                .foregroundStyle(theme[.textTertiary])
                .fixedSize()
            Rectangle().fill(theme[.divider]).frame(height: 1)
        }
        .padding(.vertical, 6)
    }

    private var parts: [String] {
        var parts: [String] = []
        if let ms = summary.durationMs { parts.append(Self.duration(ms)) }
        if let cost = summary.costUSD { parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))) }
        if summary.interrupted { parts.append("interrupted") }
        return parts.isEmpty ? ["Done"] : parts
    }

    private static func duration(_ ms: Int) -> String {
        let seconds = Double(ms) / 1000
        if seconds < 60 { return seconds.formatted(.number.precision(.fractionLength(1))) + "s" }
        return "\(Int(seconds) / 60)m \(Int(seconds) % 60)s"
    }
}

/// Selectable code-font text that scrolls once it passes `maxHeight`.
struct MonospacedText: View {
    let text: String
    var maxHeight: CGFloat?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    /// Rendering hundreds of KB in one Text stalls layout.
    private static let displayLimit = 20_000

    private var shown: String {
        text.utf8.count > Self.displayLimit ? String(text.prefix(Self.displayLimit)) + "\n… truncated" : text
    }

    var body: some View {
        let label = Text(shown)
            .font(type.codeSmall)
            .foregroundStyle(theme[.textPrimary])
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        if let maxHeight {
            ViewThatFits(in: .vertical) {
                label
                ScrollView { label }
            }
            .frame(maxHeight: maxHeight)
        } else {
            label
        }
    }
}

/// A rounded card whose header toggles a detail body.
struct DisclosureCard<Header: View, Content: View>: View {
    var tint: ColorToken?
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var isExpanded = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    header
                    Spacer(minLength: 0)
                    DisclosureChevron(isExpanded: isExpanded)
                }
                .font(type.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded {
                Rectangle().fill(theme[.cardStroke]).frame(height: 1)
                content
                    .padding(11)
                    .background(theme[.codeBackground])
                    .transition(.opacity)
            }
        }
        .background(tint.map { theme[$0].opacity(0.08) } ?? theme[.cardFill], in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(tint.map { theme[$0].opacity(0.35) } ?? theme[.cardStroke]))
    }
}
