import SwiftUI
import ParabolicKit
import ThinkingOrbs

struct ToolStep: View {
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
struct ToolGroupStep: View {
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
struct PlanChip: View {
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
