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
    /// The pane shows tool output as the agent saw it, unfiltered.
    @Entry var showsRawOutput = false
    @Entry var showChange = ChangeOpener()
}

/// How an edit card opens its file in the diff pane. Equality is the agent's identity, as with
/// `ApprovalResponder`, so a fresh closure doesn't redraw every row.
struct ChangeOpener: Equatable {
    var key: AgentID?
    var action: @MainActor (String) -> Void = { _ in }

    @MainActor func callAsFunction(_ path: String) { action(path) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
}

/// How a row sits among its neighbours: the space above it, whether it opens a reply, and whether
/// it joins the tool steps around it into one timeline.
struct RowContext: Equatable {
    var spacingAbove: CGFloat = 0
    var startsReply = false
    var linkUp = false
    var linkDown = false

    struct Line: Identifiable {
        let entry: TranscriptEntry
        let context: RowContext
        var id: String { entry.id }
    }

    private enum Kind { case user, prose, step, end, notice, other }

    private static func kind(_ entry: TranscriptEntry) -> Kind {
        guard case .item(let item) = entry else { return .step }
        return switch item {
        case .user: .user
        case .assistant, .reasoning: .prose
        case .tool: .step
        case .approval(let card): card.state == .pending ? .other : .step
        case .question(let card): card.state == .pending ? .other : .step
        case .plan: .other
        case .turnEnd: .end
        case .notice: .notice
        case .failure, .unknown: .other
        }
    }

    static func lines(for entries: [TranscriptEntry]) -> [Line] {
        let kinds = entries.map(kind)
        return entries.indices.map { i in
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
            return Line(entry: entries[i], context: context)
        }
    }
}

struct TranscriptRow: View, Equatable {
    let entry: TranscriptEntry
    var context = RowContext()
    var isKeyTarget = false

    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.context == rhs.context && lhs.isKeyTarget == rhs.isKeyTarget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if context.startsReply { ReplyHeader() }
            content
        }
        .padding(.top, context.spacingAbove)
    }

    @ViewBuilder private var content: some View {
        switch entry {
        case .item(let item): row(item)
        case .toolGroup(let cards): ToolGroupStep(cards: cards, linkUp: context.linkUp, linkDown: context.linkDown)
        case .planUpdates(let cards): PlanChip(cards: cards).timelineRail(up: context.linkUp, down: context.linkDown)
        }
    }

    @ViewBuilder private func row(_ item: TranscriptItem) -> some View {
        switch item {
        case .user(let id, let text, let attachments):
            UserMessageRow(id: id, text: text, attachments: attachments)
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
        case .question(let card):
            QuestionCardView(card: card)
                .timelineRail(up: context.linkUp, down: context.linkDown)
        case .plan(let card):
            PlanCardView(card: card)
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
    @Environment(\.showsRawOutput) private var raw
    @Environment(\.showChange) private var showChange
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    /// A finished edit opens its file's diff instead of its output, which only says it was written.
    private var editedPath: String? {
        guard !raw, card.result?.isError == false else { return nil }
        return card.call.editedPaths.first
    }

    var body: some View {
        let title = OutputFilter.title(of: card, raw: raw)
        Group {
            if !card.children.isEmpty {
                DisclosureStep {
                    StepHeader(symbol: card.symbol(raw: raw), name: title.name, detail: title.detail,
                               count: card.children.count == 1 ? "1 step" : "\(card.children.count) steps",
                               state: StepState(card), isExpanded: $0)
                } content: {
                    VStack(alignment: .leading, spacing: Timeline.reach) {
                        ForEach(Array(card.children.enumerated()), id: \.element.call.id) { index, child in
                            ToolStep(card: child, linkUp: index > 0, linkDown: index < card.children.count - 1)
                        }
                        if case .text(let text) = OutputFilter.output(of: card, raw: raw), !text.isEmpty {
                            outputBox.padding(.top, Timeline.reach)
                        }
                    }
                    .padding(.leading, Timeline.tile + 10)
                }
            } else if let editedPath {
                Button { showChange(editedPath) } label: {
                    StepHeader(symbol: card.symbol(raw: raw), name: title.name, detail: title.detail, state: StepState(card),
                               accessory: "plus.forwardslash.minus")
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Show this change")
                .accessibilityHint("Shows the file's changes in a pane")
            } else if case .file(let lines) = OutputFilter.output(of: card, raw: raw) {
                StepHeader(symbol: card.symbol(raw: raw), name: title.name,
                           detail: title.detail, count: lines.map { $0 == 1 ? "1 line" : "\($0) lines" }, state: StepState(card))
            } else {
                DisclosureStep {
                    StepHeader(symbol: card.symbol(raw: raw), name: title.name, detail: title.detail, state: StepState(card), isExpanded: $0)
                } content: {
                    outputBox.padding(.leading, Timeline.tile + 10)
                }
            }
        }
        .timelineRail(up: linkUp, down: linkDown)
    }

    private var outputBox: some View {
        output
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
    }

    @ViewBuilder private var output: some View {
        switch OutputFilter.output(of: card, raw: raw) {
        case .text(let text) where !text.isEmpty:
            MonospacedText(text: text, maxHeight: 260)
        case .tail(let end, let hidden, let all):
            TailedOutput(end: end, hiddenLines: hidden, all: all)
        case .text, .file:
            Text(card.isRunning ? "Running…" : "No output")
                .font(type.caption)
                .foregroundStyle(theme[.textTertiary])
        }
    }
}

/// The last lines of a long output, with a control that shows the rest.
private struct TailedOutput: View {
    let end: String
    let hiddenLines: Int
    let all: String
    @State private var showsAll = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(showsAll ? "Show last \(OutputFilter.shellTail) lines"
                            : "Show \(hiddenLines) earlier \(hiddenLines == 1 ? "line" : "lines")",
                   systemImage: showsAll ? "chevron.down" : "chevron.up") { showsAll.toggle() }
                .buttonStyle(.plain)
                .font(type.caption.weight(.medium))
                .foregroundStyle(theme[.accent])
            MonospacedText(text: showsAll ? all : end, maxHeight: showsAll ? 480 : nil)
        }
    }
}

/// Consecutive calls of one tool as a single step that opens onto each of them.
private struct ToolGroupStep: View {
    let cards: [ToolCard]
    let linkUp: Bool
    let linkDown: Bool

    var body: some View {
        let titles = cards.map { OutputFilter.title(of: $0) }
        DisclosureStep {
            StepHeader(symbol: cards[0].symbol(raw: false),
                       name: "\(titles[0].name) ×\(cards.count)",
                       detail: titles.map(\.detail).joined(separator: ", "), state: StepState(cards), isExpanded: $0)
        } content: {
            VStack(alignment: .leading, spacing: Timeline.reach) {
                ForEach(cards, id: \.call.id) { card in
                    ToolStep(card: card, linkUp: card.call.id != cards.first?.call.id,
                             linkDown: card.call.id != cards.last?.call.id)
                }
            }
            .padding(.leading, Timeline.tile + 10)
        }
        .timelineRail(up: linkUp, down: linkDown)
    }
}

/// A turn's to-do and plan bookkeeping, in one quiet line.
private struct PlanChip: View {
    let cards: [ToolCard]

    var body: some View {
        StepHeader(symbol: "checklist", name: "Updated plan",
                   detail: cards.count == 1 ? "" : "\(cards.count) updates", state: StepState(cards))
    }
}

/// How a step, or the steps folded into it, came out.
private enum StepState: Equatable {
    case running(ToolActivity), failed(Int), done

    init(_ card: ToolCard) { self.init([card]) }

    init(_ cards: [ToolCard]) {
        let failures = cards.count { $0.result?.isError == true }
        if let running = cards.last(where: \.isRunning) { self = .running(running.activity) }
        else { self = failures > 0 ? .failed(failures) : .done }
    }
}

/// A step that opens onto more when clicked.
private struct DisclosureStep<Header: View, Content: View>: View {
    @ViewBuilder var header: (_ isExpanded: Bool) -> Header
    @ViewBuilder var content: Content
    @State private var isExpanded = false
    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                header(isExpanded).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the details" : "Shows the details")
            if isExpanded { content.transition(.opacity) }
        }
    }
}

/// The line every step shows: what ran, on what, and how it came out.
private struct StepHeader: View {
    let symbol: String
    let name: String
    let detail: String
    var count: String?
    let state: StepState
    /// nil for a step with nothing to open.
    var isExpanded: Bool?
    /// A symbol in place of the chevron, for a step that opens something elsewhere.
    var accessory: String?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    private var isError: Bool { if case .failed = state { true } else { false } }

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: symbol, size: Timeline.tile, tint: isError ? .errorTint : nil)
            Text(name)
                .font(type.secondary.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
                .lineLimit(1)
                .layoutPriority(1)
            HStack(spacing: 6) {
                Text(detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let count { Text("· \(count)").fixedSize() }
            }
            .font(type.codeSmall)
            .foregroundStyle(theme[.textSecondary])
            Spacer(minLength: 8)
            statusMark
            if let accessory {
                Image(systemName: accessory)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme[.textTertiary])
                    .frame(width: 9)
                    .accessibilityHidden(true)
            } else {
                // Keeps the marks in one column whether or not a step opens.
                DisclosureChevron(isExpanded: isExpanded == true).opacity(isExpanded == nil ? 0 : 1)
            }
        }
        .padding(.vertical, Timeline.headerPadding)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var statusMark: some View {
        switch state {
        case .running(let activity):
            ThinkingOrb(AgentActivity.tool(activity).orb, size: .small, diameter: 16, isPaused: motion.reduced)
                .accessibilityLabel("Running")
        case .failed(let count):
            HStack(spacing: 4) {
                if count > 1 { Text("\(count)").font(type.caption) }
                Image(systemName: "xmark.circle.fill")
            }
            .foregroundStyle(theme[.errorTint])
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count > 1 ? "\(count) failed" : "Failed")
        case .done:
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

    /// Rendering hundreds of KB in one Text stalls layout. Claude caps a command's output at 30,000 characters.
    private static let displayLimit = 64_000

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
