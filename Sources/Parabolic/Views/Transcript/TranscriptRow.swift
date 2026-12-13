import SwiftUI
import ParabolicKit

struct TranscriptRow: View, Equatable {
    let item: TranscriptItem
    var isKeyTarget = false

    var body: some View {
        switch item {
        case .user(_, let text):
            HStack(spacing: 0) {
                Spacer(minLength: 60)
                Text(text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
            }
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
            DisclosureCard(tint: .red) {
                Label("Turn failed", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } content: {
                MonospacedText(text: message)
            }
        case .unknown(_, let type, let raw):
            DisclosureCard {
                Label("Unknown event", systemImage: "questionmark.circle")
                Text(type).foregroundStyle(.secondary).lineLimit(1)
            } content: {
                MonospacedText(text: raw)
            }
        }
    }
}

private struct ReasoningRow: View {
    let text: String
    let isStreaming: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(isStreaming ? "Thinking…" : "Thought")
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded {
                Text(text)
                    .italic()
                    .textSelection(.enabled)
                    .padding(.leading, 14)
            }
        }
        .font(.callout)
        .foregroundStyle(.tertiary)
    }
}

private struct ToolCardView: View {
    let card: ToolCard

    private var isError: Bool { card.result?.isError == true }
    private var output: String { card.result?.output ?? card.output }

    var body: some View {
        DisclosureCard(tint: isError ? .red : nil) {
            Image(systemName: card.call.symbol)
                .foregroundStyle(isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            Text(card.call.name).fontWeight(.medium)
            Text(card.call.summary)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if card.isRunning {
                ProgressView().controlSize(.mini)
            }
        } content: {
            if output.isEmpty {
                Text(card.isRunning ? "Running…" : "No output").foregroundStyle(.secondary)
            } else {
                MonospacedText(text: output, maxHeight: 240)
            }
        }
    }
}

private struct TurnEndRow: View {
    let summary: TurnSummary

    var body: some View {
        HStack(spacing: 10) {
            Divider()
            Text(parts.joined(separator: "  ·  "))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize()
            Divider()
        }
        .padding(.vertical, 4)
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

/// Selectable monospaced text that scrolls once it passes `maxHeight`.
struct MonospacedText: View {
    let text: String
    var maxHeight: CGFloat?

    /// Rendering hundreds of KB in one Text stalls layout.
    private static let displayLimit = 20_000

    private var shown: String {
        text.utf8.count > Self.displayLimit ? String(text.prefix(Self.displayLimit)) + "\n… truncated" : text
    }

    var body: some View {
        let label = Text(shown)
            .font(.system(.caption, design: .monospaced))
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
    var tint: Color?
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var isExpanded = false

    var body: some View {
        let color = tint ?? .secondary
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    header
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded {
                Divider().opacity(0.5)
                content.padding(10)
            }
        }
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color.opacity(0.18)))
    }
}
