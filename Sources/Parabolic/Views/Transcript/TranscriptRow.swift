import SwiftUI
import ParabolicKit
import ThinkingOrbs

/// Who is replying, for the header over each reply. Display only.
struct AgentIdentity: Equatable {
    var harness = "Agent"
    var symbol = "sparkles"
    var model = ""
}

extension EnvironmentValues {
    @Entry var agentIdentity = AgentIdentity()
}

/// How a row sits among its neighbours: the space above it, whether it opens a reply, and whether
/// it joins the tool steps around it into one timeline.
struct RowContext: Equatable {
    var spacingAbove: CGFloat = 0
    var startsReply = false
    var linkUp = false
    var linkDown = false

    struct Line: Identifiable {
        let item: TranscriptItem
        let context: RowContext
        var id: String { item.id }
    }

    private enum Kind { case user, prose, step, end, notice, other }

    private static func kind(_ item: TranscriptItem) -> Kind {
        switch item {
        case .user: .user
        case .assistant, .reasoning: .prose
        case .tool: .step
        case .approval(let card): card.state == .pending ? .other : .step
        case .turnEnd: .end
        case .notice: .notice
        case .failure, .unknown: .other
        }
    }

    static func lines(for items: [TranscriptItem]) -> [Line] {
        let kinds = items.map(kind)
        return items.indices.map { i in
            let kind = kinds[i]
            let previous = i > 0 ? kinds[i - 1] : nil
            let next = i + 1 < kinds.count ? kinds[i + 1] : nil
            var context = RowContext()
            context.spacingAbove = switch (previous, kind) {
            case (nil, _): 0
            case (_, .user): 36
            case (.user, _): 20
            case (.step, .step): 6
            case (_, .end): 10
            default: 14
            }
            context.startsReply = previous == .user && kind != .user && kind != .end && kind != .notice
            context.linkUp = kind == .step && previous == .step
            context.linkDown = kind == .step && next == .step
            return Line(item: items[i], context: context)
        }
    }
}

struct TranscriptRow: View, Equatable {
    let item: TranscriptItem
    var context = RowContext()
    var isKeyTarget = false

    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.context == rhs.context && lhs.isKeyTarget == rhs.isKeyTarget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if context.startsReply { ReplyHeader() }
            content
        }
        .padding(.top, context.spacingAbove)
    }

    @ViewBuilder private var content: some View {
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
                    .padding(.vertical, 10)
                    .background(theme[.userBubble], in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        case .assistant(_, let text, _):
            MarkdownView(text: text)
                .textSelection(.enabled)
        case .reasoning(_, let text, let isStreaming):
            ReasoningRow(text: text, isStreaming: isStreaming)
        case .tool(let card):
            ToolStep(card: card, linkUp: context.linkUp, linkDown: context.linkDown)
        case .approval(let card):
            ApprovalCardView(card: card, isKeyTarget: isKeyTarget)
                .timelineRail(up: context.linkUp, down: context.linkDown)
        case .turnEnd(_, let summary):
            TurnEndRow(summary: summary)
        case .failure(_, let message):
            DisclosureCard(tint: .errorTint) {
                IconTile(symbol: "exclamationmark.triangle.fill", size: 22, tint: .errorTint)
                Text("Turn failed").fontWeight(.semibold).foregroundStyle(theme[.errorTint])
                Text(message.split(separator: "\n").first.map(String.init) ?? "")
                    .foregroundStyle(theme[.textSecondary])
                    .lineLimit(1)
            } content: {
                MonospacedText(text: message)
            }
        case .notice(_, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "info.circle")
                    .accessibilityHidden(true)
                Text(text)
                    .lineSpacing(type.bodyLineSpacing)
                    .textSelection(.enabled)
            }
            .font(type.secondary)
            .foregroundStyle(theme[.textSecondary])
        case .unknown(_, let type, let raw):
            DisclosureCard {
                IconTile(symbol: "questionmark", size: 22)
                Text("Unrecognized event").fontWeight(.medium).foregroundStyle(theme[.textPrimary])
                Text(type).foregroundStyle(theme[.textSecondary]).lineLimit(1)
            } content: {
                MonospacedText(text: raw)
            }
        }
    }
}

/// Opens each reply: which agent is answering, on which model.
private struct ReplyHeader: View {
    @Environment(\.agentIdentity) private var identity
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 8) {
            IconTile(symbol: identity.symbol, size: 22, tint: .accent)
            Text(identity.harness)
                .font(type.secondary.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
            if !identity.model.isEmpty {
                Text(identity.model)
                    .font(type.caption)
                    .foregroundStyle(theme[.textTertiary])
            }
        }
        .accessibilityElement(children: .combine)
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
            .accessibilityHidden(true)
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
                    if isStreaming {
                        ThinkingOrb(.solving, size: .small, diameter: 14, isPaused: motion.reduced)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "brain")
                    }
                    Text(isStreaming ? "Thinking…" : "Thought process")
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
        .foregroundStyle(theme[.textSecondary])
    }
}

/// One tool call as a step on a timeline: consecutive steps share a rail through their tiles.
private struct ToolStep: View {
    let card: ToolCard
    let linkUp: Bool
    let linkDown: Bool
    @State private var isExpanded = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    private static let tile = Timeline.tile
    private static let headerPadding = Timeline.headerPadding

    private var isError: Bool { card.result?.isError == true }
    private var output: String { card.result?.output ?? card.output }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: card.call.symbol, size: Self.tile, tint: isError ? .errorTint : nil)
                    Text(card.call.name)
                        .font(type.secondary.weight(.semibold))
                        .foregroundStyle(theme[.textPrimary])
                    Text(card.call.summary)
                        .font(type.codeSmall)
                        .foregroundStyle(theme[.textSecondary])
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    statusMark
                    DisclosureChevron(isExpanded: isExpanded)
                }
                .padding(.vertical, Self.headerPadding)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the output" : "Shows the output")

            if isExpanded {
                Group {
                    if output.isEmpty {
                        Text(card.isRunning ? "Running…" : "No output")
                            .font(type.caption)
                            .foregroundStyle(theme[.textTertiary])
                    } else {
                        MonospacedText(text: output, maxHeight: 260)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
                .padding(.leading, Self.tile + 10)
                .transition(.opacity)
            }
        }
        .timelineRail(up: linkUp, down: linkDown)
    }

    @ViewBuilder private var statusMark: some View {
        if card.isRunning {
            ThinkingOrb(AgentActivity.tool(card.call.activity).orb, size: .small, diameter: 16, isPaused: motion.reduced)
                .accessibilityLabel("Running")
        } else if isError {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(theme[.errorTint])
                .accessibilityLabel("Failed")
        } else {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme[.statusFinished])
                .accessibilityLabel("Done")
        }
    }
}

/// Geometry every timeline step shares, so the rail runs through each step's tile.
enum Timeline {
    static let tile: CGFloat = 24
    static let headerPadding: CGFloat = 4
    /// Matches the 6pt gap `RowContext` leaves between consecutive steps.
    static let reach: CGFloat = 6
}

extension View {
    /// Joins a step's tile to the steps above and below it.
    func timelineRail(up: Bool, down: Bool) -> some View {
        modifier(TimelineRailModifier(up: up, down: down))
    }
}

private struct TimelineRailModifier: ViewModifier {
    let up: Bool
    let down: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background(alignment: .topLeading) {
            if up || down {
                TimelineRail(up: up, down: down, tileTop: Timeline.reach + Timeline.headerPadding, tile: Timeline.tile)
                    .fill(theme[.quoteBar])
                    .frame(width: Timeline.tile)
                    .padding(.vertical, -Timeline.reach)
            }
        }
    }
}

/// The line joining a step's tile to the steps above and below it.
nonisolated private struct TimelineRail: Shape {
    let up: Bool
    let down: Bool
    let tileTop: CGFloat
    let tile: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let width: CGFloat = 1.5
        let gap: CGFloat = 3
        if up {
            path.addRect(CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: max(0, tileTop - gap)))
        }
        if down {
            let y = rect.minY + tileTop + tile + gap
            path.addRect(CGRect(x: rect.midX - width / 2, y: y, width: width, height: max(0, rect.maxY - y)))
        }
        return path
    }
}

private struct TurnEndRow: View {
    let summary: TurnSummary
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(theme[.divider]).frame(height: 1)
            HStack(spacing: 6) {
                Image(systemName: summary.interrupted ? "stop.circle" : "checkmark")
                    .font(.system(size: 9, weight: .bold))
                Text(parts.joined(separator: "  ·  "))
                    .monospacedDigit()
            }
            .font(type.caption)
            .foregroundStyle(theme[.textTertiary])
            .fixedSize()
            Rectangle().fill(theme[.divider]).frame(height: 1)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var parts: [String] {
        var parts: [String] = [summary.interrupted ? "Stopped" : "Done"]
        if let ms = summary.durationMs { parts[0] += " in " + Self.duration(ms) }
        if let cost = summary.costUSD { parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4)))) }
        return parts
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
            .lineSpacing(2)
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
                HStack(spacing: 10) {
                    header
                    Spacer(minLength: 0)
                    DisclosureChevron(isExpanded: isExpanded)
                }
                .font(type.secondary)
                .padding(.horizontal, 10)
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
        .background(tint.map { theme[$0].opacity(0.07) } ?? theme[.cardFill], in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(tint.map { theme[$0].opacity(0.3) } ?? theme[.cardStroke]))
    }
}
