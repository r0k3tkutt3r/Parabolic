import Foundation

/// What a transcript shows for its rows: each item as it is, or tool noise folded away.
public enum TranscriptEntry: Identifiable, Hashable, Sendable {
    case item(TranscriptItem)
    /// Consecutive calls of one tool, oldest first; always two or more.
    case toolGroup([ToolCard])
    /// A turn's to-do and plan bookkeeping, standing where its first call was.
    case planUpdates([ToolCard])
    /// A turn's finished, successful steps in a row, folded under one summary.
    case steps(StepRun)

    /// The first row's id, so a group keeps its place in a lazy list as calls join it.
    public var id: String {
        switch self {
        case .item(let item): item.id
        case .toolGroup(let cards): cards[0].call.id
        case .planUpdates(let cards): "plan-\(cards[0].call.id)"
        case .steps(let run): run.id
        }
    }

    /// Whether the transcript item with this id is drawn inside this entry.
    public func contains(item id: String) -> Bool {
        switch self {
        case .item(let item): item.id == id
        case .toolGroup(let cards), .planUpdates(let cards): cards.contains { $0.call.id == id }
        case .steps(let run): run.entries.contains { $0.contains(item: id) }
        }
    }
}

/// A tool card's text as the transcript shows it.
public enum ToolOutput: Hashable, Sendable {
    /// The whole output.
    case text(String)
    /// The end of a long output; `all` is the rest of it too.
    case tail(String, hiddenLines: Int, all: String)
    /// A file that was read, by its length. nil when the result has no text to count, as for an image.
    case file(lines: Int?)
}

/// Collapses tool-call noise when the transcript is drawn. The events on disk stay raw, and a pane
/// can turn the filter off to see them.
public enum OutputFilter {
    public static let shellTail = 20

    // MARK: Costs

    /// Every cost shown anywhere. Something spent never reads as nothing.
    public static func cost(_ usd: Double, locale: Locale = .current) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: locale).precision(.fractionLength(2))
        let shown = usd.formatted(style)
        return usd > 0 && shown == 0.0.formatted(style) ? "under \(0.01.formatted(style))" : shown
    }

    // MARK: Rows

    /// Runs on every streamed delta, so it looks only at what each card is, never at its output.
    public static func entries(_ items: [TranscriptItem], raw: Bool = false) -> [TranscriptEntry] {
        raw ? items.map(TranscriptEntry.item) : foldingSteps(gatheringPlanUpdates(droppingDeniedSteps(items)))
    }

    /// Rule: a denied call is its record alone, not also the step that failed for it, even among a subagent's.
    static func droppingDeniedSteps(_ items: [TranscriptItem]) -> [TranscriptItem] {
        let denied = Set(items.compactMap { item -> String? in
            if case .approval(let card) = item, card.state == .decided(.deny) { card.approval.call } else { nil }
        })
        guard !denied.isEmpty else { return items }
        return items.compactMap { if case .tool(let card) = $0 { card.dropping(calls: denied).map(TranscriptItem.tool) } else { $0 } }
    }

    /// Rule: a turn's bookkeeping calls become one entry. One that failed stays a row of its own.
    static func gatheringPlanUpdates(_ items: [TranscriptItem]) -> [TranscriptEntry] {
        var entries: [TranscriptEntry] = []
        var updates: (index: Int, cards: [ToolCard])?
        for item in items {
            switch item {
            case .tool(let card) where card.isBookkeeping && card.result?.isError != true:
                let index = updates?.index ?? entries.count
                let cards = (updates?.cards ?? []) + [card]
                updates = (index, cards)
                if index == entries.count { entries.append(.planUpdates(cards)) } else { entries[index] = .planUpdates(cards) }
            case .turnEnd, .failure:
                updates = nil
                entries.append(.item(item))
            default:
                entries.append(.item(item))
            }
        }
        return entries
    }

    /// Rule: consecutive calls of the same tool become one group.
    static func foldingRepeats(_ entries: [TranscriptEntry]) -> [TranscriptEntry] {
        var folded: [TranscriptEntry] = []
        var run: [ToolCard] = []
        func flush() {
            if run.count > 1 { folded.append(.toolGroup(run)) } else if let card = run.first { folded.append(.item(.tool(card))) }
            run = []
        }
        for entry in entries {
            guard case .item(.tool(let card)) = entry else {
                flush()
                folded.append(entry)
                continue
            }
            if let last = run.last, !last.isSameTool(as: card) { flush() }
            run.append(card)
        }
        flush()
        return folded
    }

    /// Fewest steps worth folding: below this the rows are already short.
    static let minimumRun = 3

    /// Rule: finished, successful steps in a row, within one turn, fold into one group, with the
    /// approvals that allowed them. Anything else (a failure, a running step, any prose or a
    /// request still open or refused) ends the run and stays in view.
    /// Repeats fold inside a group and among what's left outside, so a running call never pulls
    /// finished ones out of their group.
    static func foldingSteps(_ entries: [TranscriptEntry]) -> [TranscriptEntry] {
        var folded: [TranscriptEntry] = []
        var outside: [TranscriptEntry] = []
        var run: [TranscriptEntry] = []
        func endRun() {
            let grouped = foldingRepeats(run)
            // One row is already as short as a group of it.
            if grouped.count > 1, let steps = StepRun(grouped), steps.stepCount >= minimumRun {
                folded += foldingRepeats(outside) + [.steps(steps)]
                outside = []
            } else {
                outside += run
            }
            run = []
        }
        for entry in entries {
            if entry.isRoutine {
                run.append(entry)
            } else {
                endRun()
                outside.append(entry)
            }
        }
        endRun()
        return folded + foldingRepeats(outside)
    }

    // MARK: Output

    public static func output(of card: ToolCard, raw: Bool = false) -> ToolOutput {
        let text = card.result?.output ?? card.output
        if raw { return .text(text) }
        if card.activity == .reading, let result = card.result, !result.isError, let read = fileRead(result.output, by: card) {
            return read
        }
        let clean = cleaned(text)
        return card.isShell ? tail(clean) : .text(clean)
    }

    /// A card's name and the one line beside it. A read is named for its file, whichever command read it.
    public static func title(of card: ToolCard, raw: Bool = false) -> (name: String, detail: String) {
        guard !raw else { return (card.call.name, card.call.summary) }
        guard card.activity == .reading else { return (ToolSummary.mcpTitle(card.call.name) ?? card.call.name, card.call.summary) }
        var paths: [String] = []
        if case .array(let reads)? = card.call.input?["reads"] { paths = reads.compactMap(\.string) }
        return ("Read", paths.isEmpty ? card.call.summary : paths.joined(separator: ", "))
    }

    /// Rule: a file read is only its length. nil when the text isn't the file, as when Claude says
    /// the file is empty. Claude numbers each line, and shows the file's final newline as an empty
    /// numbered line, which no editor counts.
    private static func fileRead(_ text: String, by card: ToolCard) -> ToolOutput? {
        guard !text.isEmpty else { return .file(lines: card.isShell ? 0 : nil) }
        let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let numbered = lines.compactMap(afterNumber)
        if card.isShell, afterNumber(lines[0]) == nil {
            return .file(lines: lines.last?.isEmpty == true ? lines.count - 1 : lines.count)
        }
        guard let last = numbered.last else { return nil }
        let isExcerpt = card.call.input?["limit"] != nil
        return .file(lines: numbered.count - (last.isEmpty && !isExcerpt ? 1 : 0))
    }

    /// What follows the number Claude puts before a file's line, or nil when the line has none.
    /// Scanned by hand: a long file's every line passes here as its row scrolls into view.
    private static func afterNumber(_ line: Substring.UTF8View) -> Substring.UTF8View? {
        let digits = line.drop { $0 == UInt8(ascii: " ") }
        let rest = digits.drop { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        guard rest.startIndex > digits.startIndex, rest.first == UInt8(ascii: "\t") else { return nil }
        return rest.dropFirst()
    }

    /// Rule: shell output shows its last lines.
    static func tail(_ text: String) -> ToolOutput {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let hidden = lines.count - shellTail
        guard hidden > 0 else { return .text(text) }
        return .tail(lines.suffix(shellTail).joined(separator: "\n"), hiddenLines: hidden, all: text)
    }

    /// Rule: no terminal escapes, no overwritten progress frames, no runs of blank lines.
    static func cleaned(_ text: String) -> String {
        var kept: [Substring] = []
        let plain = text.replacing(terminalEscape, with: "").replacing("\r\n", with: "\n")
        for line in plain.split(separator: "\n", omittingEmptySubsequences: false) {
            // A carriage return starts the line over, so a terminal ends up showing the last frame.
            let shown = line.split(separator: "\r").last ?? ""
            let isBlank = shown.allSatisfy(\.isWhitespace)
            if isBlank, kept.last.map({ $0.isEmpty }) ?? true { continue }
            kept.append(isBlank ? "" : shown)
        }
        while kept.last?.isEmpty == true { kept.removeLast() }
        return kept.joined(separator: "\n")
    }

    /// CSI sequences (colours, cursor moves), OSC sequences (titles, links), and the two- and
    /// three-character ones.
    private nonisolated(unsafe) static let terminalEscape =
        /\u{1B}(?:\[[0-?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)|[ -\/]+[0-~]|[0-Z\\^-~])/
            .matchingSemantics(.unicodeScalar)
}

extension TranscriptEntry {
    fileprivate var isRoutine: Bool {
        switch self {
        case .item(.tool(let card)): card.isFinishedWithoutError
        // Bookkeeping is quiet even while it runs, and a failed update is already a row of its own.
        // Waiting for it would break a group apart on every update of the checklist.
        case .planUpdates: true
        case .item(.approval(let card)): card.isAllowed
        default: false
        }
    }
}

extension ApprovalCard {
    fileprivate var isAllowed: Bool {
        if case .decided(let decision) = state { decision != .deny } else { false }
    }
}

extension ToolCard {
    /// Whether this is the call with the id, or a subagent's call under it is.
    public func holds(call id: String) -> Bool {
        call.id == id || children.contains { $0.holds(call: id) }
    }

    /// The card without these calls at any depth; nil when it is one of them.
    fileprivate func dropping(calls ids: Set<String>) -> ToolCard? {
        guard !ids.contains(call.id) else { return nil }
        guard !children.isEmpty else { return self }
        var kept = self
        kept.children = children.compactMap { $0.dropping(calls: ids) }
        return kept
    }

    /// Done, and neither it nor anything a subagent did under it failed.
    fileprivate var isFinishedWithoutError: Bool {
        result?.isError == false && children.allSatisfy(\.isFinishedWithoutError)
    }

    /// Reads are one tool however they were made, so Codex's `cat` runs fold apart from its other commands.
    fileprivate func isSameTool(as other: ToolCard) -> Bool {
        activity == .reading || other.activity == .reading ? activity == other.activity : call.name == other.call.name
    }
}
