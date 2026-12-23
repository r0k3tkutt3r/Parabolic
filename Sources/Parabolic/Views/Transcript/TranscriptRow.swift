import SwiftUI
import AppKit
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
    /// Who wrote the reply, when the agent has moved to another harness since; nil for the current one.
    var speaker: AgentIdentity?
    /// What the turn this row ends wrote, when it wrote anything.
    var changes: TurnChanges?
    /// On a failed turn, the message that asked for it.
    var prompt: Prompt?

    struct Prompt: Equatable {
        let text: String
        let attachments: [Attachment]
    }

    struct Line: Identifiable {
        let entry: TranscriptEntry
        let context: RowContext
        var id: String { entry.id }
    }

    private enum Kind { case user, prose, step, end, notice, handoff, other }

    private static func kind(_ entry: TranscriptEntry) -> Kind {
        guard case .item(let item) = entry else { return .step }
        return switch item {
        case .user: .user
        case .assistant, .reasoning: .prose
        case .tool: .step
        case .approval, .question, .plan: .other
        case .turnEnd: .end
        case .notice: .notice
        case .handoff: .handoff
        case .failure, .unknown: .other
        }
    }

    static func lines(for entries: [TranscriptEntry]) -> [Line] {
        let kinds = entries.map(kind)
        let speakers = speakers(of: entries)
        let changes = TurnChanges.byEndRow(of: entries)
        var prompt: Prompt?
        return entries.indices.map { i in
            let kind = kinds[i]
            let previous = i > 0 ? kinds[i - 1] : nil
            let next = i + 1 < kinds.count ? kinds[i + 1] : nil
            var context = RowContext()
            context.spacingAbove = switch (previous, kind) {
            case (nil, _): 0
            case (_, .user): Layout.turnSpacing
            case (.user, _): Layout.rowInset
            case (.step, .step): Layout.metadataSpacing
            default: Layout.rowInset
            }
            context.startsReply = (previous == .user || previous == .handoff) && kind != .user && kind != .end && kind != .notice
            context.linkUp = kind == .step && previous == .step
            context.linkDown = kind == .step && next == .step
            if context.startsReply { context.speaker = speakers[i] }
            context.changes = changes[entries[i].id]
            switch entries[i] {
            case .item(.user(_, let text, let attachments)): prompt = Prompt(text: text, attachments: attachments)
            case .item(.failure): context.prompt = prompt
            default: break
            }
            return Line(entry: entries[i], context: context)
        }
    }

    /// Each handoff says who wrote the rows above it, up to the one before.
    private static func speakers(of entries: [TranscriptEntry]) -> [AgentIdentity?] {
        var speakers = [AgentIdentity?](repeating: nil, count: entries.count)
        var speaker: AgentIdentity?
        for i in entries.indices.reversed() {
            if case .item(.handoff(_, let handoff)) = entries[i] {
                speaker = AgentIdentity(harness: handoff.from.displayName, symbol: handoff.from.symbol, model: handoff.fromModel)
            }
            speakers[i] = speaker
        }
        return speakers
    }
}

struct TranscriptRow: View, Equatable {
    let entry: TranscriptEntry
    var context = RowContext()
    var isKeyTarget = false
    var revealed: RevealTarget?

    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.context == rhs.context && lhs.isKeyTarget == rhs.isKeyTarget
            && lhs.revealed == rhs.revealed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if context.startsReply { ReplyHeader(speaker: context.speaker) }
            if let changes = context.changes { ChangedFilesSummary(changes: changes) }
            content
                .findMark(marksItself ? revealed : nil)
                .environment(\.revealed, revealed)
        }
        .padding(.top, context.spacingAbove)
    }

    /// Steps mark the call inside them; every other row is marked whole.
    private var marksItself: Bool {
        switch entry {
        case .item(.tool), .toolGroup, .planUpdates, .steps: false
        case .item: true
        }
    }

    @ViewBuilder private var content: some View {
        switch entry {
        case .item(let item): row(item)
        case .toolGroup(let cards): ToolGroupStep(cards: cards, linkUp: context.linkUp, linkDown: context.linkDown)
        case .planUpdates(let cards): PlanChip(cards: cards).timelineRail(up: context.linkUp, down: context.linkDown)
        case .steps(let run): StepRunStep(run: run, linkUp: context.linkUp, linkDown: context.linkDown)
        }
    }

    @ViewBuilder private func row(_ item: TranscriptItem) -> some View {
        switch item {
        case .user(let id, let text, let attachments):
            UserMessageRow(id: id, text: text, attachments: attachments)
        case .assistant(_, let text, let isStreaming):
            MarkdownView(text: text)
                .environment(\.matrixDecodesText, theme.isMatrix && isStreaming && !motion.reduced)
                .textSelection(.enabled)
        case .reasoning(_, let text, let isStreaming):
            ReasoningRow(text: text, isStreaming: isStreaming)
        case .tool(let card):
            ToolStep(card: card, linkUp: context.linkUp, linkDown: context.linkDown)
        case .approval(let card):
            ApprovalCardView(card: card, isKeyTarget: isKeyTarget)
        case .question(let card):
            QuestionCardView(card: card)
        case .plan(let card):
            PlanCardView(card: card)
        case .turnEnd(_, let summary):
            TurnEndRow(summary: summary)
        case .failure(_, let message):
            FailureRow(message: message, prompt: context.prompt)
        case .handoff(_, let handoff):
            HandoffRow(handoff: handoff)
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
                WrappingRow(spacing: 10, lineSpacing: 2) {
                    Text("Unrecognized event").fontWeight(.medium).foregroundStyle(theme[.textPrimary])
                    Text(type).foregroundStyle(theme[.textSecondary])
                }
            } content: {
                MonospacedText(text: raw)
            }
        }
    }
}

/// Why a turn failed and what to do about it, over the text the harness gave. Nothing here sends:
/// "Edit and resend" only fills the message box.
private struct FailureRow: View {
    let message: String
    let prompt: RowContext.Prompt?
    @State private var isExpanded = false
    @State private var copied = false
    @Environment(\.composerDraft) private var draft
    @Environment(\.revealed) private var revealed
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    var body: some View {
        let diagnosis = FailureDiagnosis.diagnose(message)
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                IconTile(symbol: "exclamationmark.triangle.fill", size: 22, tint: .errorTint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(diagnosis.title)
                        .font(chrome.groupTitle)
                        .foregroundStyle(theme[.errorTint])
                        .accessibilityLabel(diagnosis.cause == .unknown ? diagnosis.title : "Turn failed. \(diagnosis.title)")
                    Text(diagnosis.explanation)
                        .foregroundStyle(theme[.textSecondary])
                    Text(diagnosis.nextStep)
                        .foregroundStyle(theme[.textPrimary])
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    detailsToggle
                    Spacer(minLength: 0)
                    actions
                }
                VStack(alignment: .leading, spacing: 8) {
                    detailsToggle
                    actions
                }
            }
            if isExpanded {
                MonospacedText(text: message, maxHeight: 320)
                    .padding(11)
                    .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(.opacity)
            }
        }
        .font(chrome.status)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme[.errorTint].opacity(0.07), in: shape)
        .overlay(shape.strokeBorder(theme[.errorTint].opacity(0.3)))
        .opensWhenRevealed(revealed?.matchRequest, $isExpanded)
    }

    private var detailsToggle: some View {
        Button {
            withAnimation(motion.spring) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                DisclosureChevron(isExpanded: isExpanded)
                Text("Details")
            }
            .foregroundStyle(theme[.textSecondary])
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Shown" : "Hidden")
    }

    private var actions: some View {
        WrappingRow(spacing: 8, lineSpacing: 8) {
            Button(copied ? "Copied" : "Copy details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            if let prompt, let draft {
                Button("Edit and resend") { draft.put(prompt.text, attachments: prompt.attachments) }
                    .help("Put your message back in the message box. Nothing is sent.")
            }
        }
        .buttonStyle(.bordered)
    }
}

/// Opens each reply: which agent is answering, on which model.
private struct ReplyHeader: View {
    let speaker: AgentIdentity?
    @Environment(\.agentIdentity) private var current
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        let identity = speaker ?? current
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

/// The line between two harnesses' parts of one conversation. It opens to what the new one was told.
private struct HandoffRow: View {
    let handoff: Handoff
    @State private var isExpanded = false
    @Environment(\.revealed) private var revealed
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 9, weight: .bold))
                            .accessibilityHidden(true)
                        Text("\(handoff.from.displayName) hit its usage limit. \(handoff.to.displayName) took over.")
                            .multilineTextAlignment(.center)
                        DisclosureChevron(isExpanded: isExpanded)
                    }
                    .font(type.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .layoutPriority(1)
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide what \(handoff.to.displayName) was told" : "Show what \(handoff.to.displayName) was told")
            if isExpanded {
                MonospacedText(text: handoff.message, maxHeight: 320)
                    .padding(11)
                    .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 4)
        .opensWhenRevealed(revealed?.matchRequest, $isExpanded)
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
    @Environment(\.revealed) private var revealed
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion
    @Environment(\.pausesActivityOrbs) private var pausesActivityOrbs

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if isStreaming {
                        ThinkingOrb(.solving, size: .small, diameter: 14, isPaused: motion.reduced || pausesActivityOrbs)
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
        .opensWhenRevealed(revealed?.matchRequest, $isExpanded)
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
                ViewThatFits(in: .horizontal) {
                    Text(parts.joined(separator: "  ·  "))
                    Text(parts.joined(separator: "\n"))
                }
                .monospacedDigit()
            }
            .font(type.caption)
            .foregroundStyle(theme[.textTertiary])
            .layoutPriority(1)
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

/// A row that goes on to more lines when it runs out of width, so it is never wider than it is offered.
/// One row wider than the transcript shifts all of them, which cuts them off at both edges.
private nonisolated struct WrappingRow: SwiftUI.Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        let frames = frames(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(in: proposal.width ?? .infinity, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(in room: CGFloat, _ subviews: SwiftUI.LayoutSubviews) -> [CGRect] {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        var frames: [CGRect] = []
        var top: CGFloat = 0
        for line in LineWrap.lines(widths, spacing: spacing, in: room) {
            let sizes = line.map { subviews[$0].sizeThatFits(ProposedViewSize(width: min(widths[$0], room), height: nil)) }
            let height = sizes.map(\.height).max() ?? 0
            var x: CGFloat = 0
            for size in sizes {
                frames.append(CGRect(origin: CGPoint(x: x, y: top + (height - size.height) / 2), size: size))
                x += size.width + spacing
            }
            top += height + lineSpacing
        }
        return frames
    }
}

/// A rounded card whose header toggles a detail body.
struct DisclosureCard<Header: View, Content: View>: View {
    var tint: ColorToken?
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    @State private var isExpanded = false
    @Environment(\.revealed) private var revealed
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
        .opensWhenRevealed(revealed?.matchRequest, $isExpanded)
    }
}
