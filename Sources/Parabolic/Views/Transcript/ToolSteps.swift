import SwiftUI
import ParabolicKit

/// One tool call as a step on a timeline: consecutive steps share a rail through their tiles.
struct ToolStep: View {
    let card: ToolCard
    let linkUp: Bool
    let linkDown: Bool
    @Environment(\.showsRawOutput) private var raw
    @Environment(\.showChange) private var showChange
    @Environment(\.revealed) private var revealed
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    /// A finished edit opens its file's diff instead of its output, which only says it was written.
    private var editedPath: String? {
        guard !raw, card.result?.isError == false else { return nil }
        return card.call.editedPaths.first
    }

    /// Set when this call is the one being shown.
    private var mark: RevealTarget? { revealed?.target == card.call.id ? revealed : nil }

    /// Set when something to show is inside: a call under this one, or a match in its output.
    private var opens: Int? {
        guard let revealed, card.holds(call: revealed.target) else { return nil }
        return revealed.target == card.call.id ? revealed.matchRequest : revealed.request
    }

    /// A file read shows only its length, unless the reader is being shown something in it.
    private var shownOutput: ToolOutput {
        let filtered = OutputFilter.output(of: card, raw: raw)
        if case .file = filtered, mark != nil { return OutputFilter.output(of: card, raw: true) }
        return filtered
    }

    var body: some View {
        let title = OutputFilter.title(of: card, raw: raw)
        Group {
            if !card.children.isEmpty {
                DisclosureStep(opens: opens) {
                    StepHeader(symbol: card.symbol, name: title.name, detail: title.detail,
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
                    StepHeader(symbol: card.symbol, name: title.name, detail: title.detail, state: StepState(card),
                               accessory: "plus.forwardslash.minus")
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Show this change")
                .accessibilityHint("Shows the file's changes in a pane")
            } else if !raw, mark == nil, case .file(let lines)? = OutputFilter.fileRead(of: card) {
                StepHeader(symbol: card.symbol, name: title.name,
                           detail: title.detail, count: lines.map { $0 == 1 ? "1 line" : "\($0) lines" }, state: StepState(card))
            } else {
                DisclosureStep(opens: opens) {
                    StepHeader(symbol: card.symbol, name: title.name, detail: title.detail, state: StepState(card), isExpanded: $0)
                } content: {
                    outputBox.padding(.leading, Timeline.tile + 10)
                }
            }
        }
        .findMark(mark)
        .timelineRail(up: linkUp, down: linkDown)
    }

    private var outputBox: some View { OutputBox { output } }

    @ViewBuilder private var output: some View {
        switch shownOutput {
        case .text(let text) where !text.isEmpty:
            MonospacedText(text: text, maxHeight: 260)
        case .tail(let end, let hidden, let all):
            TailedOutput(end: end, hiddenLines: hidden, all: all, opens: mark?.request)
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
    var opens: Int?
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
        .opensWhenRevealed(opens, $showsAll)
    }
}

/// Consecutive calls of one tool as a single step that opens onto each of them.
struct ToolGroupStep: View {
    let cards: [ToolCard]
    let linkUp: Bool
    let linkDown: Bool
    @Environment(\.revealed) private var revealed

    var body: some View {
        let titles = cards.map { OutputFilter.title(of: $0) }
        let holds = revealed.flatMap { shown in cards.contains { $0.holds(call: shown.target) } ? shown : nil }
        DisclosureStep(opens: holds?.request) { isExpanded in
            StepHeader(symbol: ToolCard.groupKind(cards).symbol,
                       name: "\(titles[0].name) ×\(cards.count)",
                       detail: titles.map(\.detail).joined(separator: ", "), state: StepState(cards), isExpanded: isExpanded)
                .findMark(isExpanded ? nil : holds)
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

/// A turn's finished steps as one line that opens onto each of them.
struct StepRunStep: View {
    let run: StepRun
    let linkUp: Bool
    let linkDown: Bool
    @Environment(\.revealed) private var revealed

    var body: some View {
        let holds = revealed.flatMap { run.contains(card: $0.target) ? $0 : nil }
        DisclosureStep(opens: holds?.request) { isExpanded in
            StepHeader(symbol: "square.stack", name: run.summary, detail: "", state: .done, isExpanded: isExpanded)
                .findMark(isExpanded ? nil : holds)
        } content: {
            VStack(alignment: .leading, spacing: Timeline.reach) {
                ForEach(Array(run.entries.enumerated()), id: \.element.id) { index, entry in
                    step(entry, up: index > 0, down: index < run.entries.count - 1)
                }
            }
            .padding(.leading, Timeline.tile + 10)
        }
        .timelineRail(up: linkUp, down: linkDown)
    }

    @ViewBuilder private func step(_ entry: TranscriptEntry, up: Bool, down: Bool) -> some View {
        switch entry {
        case .item(.tool(let card)): ToolStep(card: card, linkUp: up, linkDown: down)
        case .toolGroup(let cards): ToolGroupStep(cards: cards, linkUp: up, linkDown: down)
        case .planUpdates(let cards): PlanChip(cards: cards).timelineRail(up: up, down: down)
        case .item(.approval(let card)):
            ApprovalCardView(card: card, isKeyTarget: false)
                .findMark(revealed?.target == card.id ? revealed : nil)
        // A run holds only steps and their approvals.
        case .item, .steps: EmptyView()
        }
    }
}

/// A turn's to-do and plan bookkeeping, in one quiet line.
struct PlanChip: View {
    let cards: [ToolCard]
    @Environment(\.revealed) private var revealed

    var body: some View {
        StepHeader(symbol: "checklist", name: "Updated plan",
                   detail: cards.count == 1 ? "" : "\(cards.count) updates", state: StepState(cards))
            .findMark(cards.contains { $0.call.id == revealed?.target } ? revealed : nil)
    }
}

/// An event no parser knows: one quiet line that opens onto its raw text.
struct UnknownStep: View {
    let type: String
    let raw: String

    var body: some View {
        DisclosureStep {
            StepHeader(symbol: "questionmark", name: "Unrecognized event", detail: type, isExpanded: $0)
        } content: {
            OutputBox { MonospacedText(text: raw, maxHeight: 260) }.padding(.leading, Timeline.tile + 10)
        }
    }
}

private struct OutputBox<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.cardStroke]))
    }
}

/// How a step, or the steps folded into it, came out.
private enum StepState: Equatable {
    case running, failed(Int), done

    init(_ card: ToolCard) { self.init([card]) }

    init(_ cards: [ToolCard]) {
        let failures = cards.count { $0.result?.isError == true }
        if cards.contains(where: \.isRunning) { self = .running }
        else { self = failures > 0 ? .failed(failures) : .done }
    }
}

/// A step that opens onto more when clicked.
private struct DisclosureStep<Header: View, Content: View>: View {
    /// The request to show something inside, which opens it.
    var opens: Int?
    @ViewBuilder var header: (_ isExpanded: Bool) -> Header
    /// Built only while the step is open, so a closed one never cleans its output.
    @ViewBuilder var content: () -> Content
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
            if isExpanded { content().transition(.opacity) }
        }
        .opensWhenRevealed(opens, $isExpanded)
    }
}

/// The line every step shows: what ran, on what, and how it came out.
private struct StepHeader: View {
    let symbol: String
    let name: String
    let detail: String
    var count: String?
    /// nil for a line that didn't run, so has no outcome.
    var state: StepState?
    /// nil for a step with nothing to open.
    var isExpanded: Bool?
    /// A symbol in place of the chevron, for a step that opens something elsewhere.
    var accessory: String?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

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
        case nil:
            EmptyView()
        case .running:
            // Still, so the line at the foot of the transcript is the only thing that moves.
            Image(systemName: "circle.dotted")
                .foregroundStyle(theme[.textSecondary])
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
            // Unseen, but it keeps the chevrons in one column and still says "Done".
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.clear)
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
