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
        raw ? items.map(TranscriptEntry.item) : foldingSteps(gatheringPlanUpdates(visible(items)))
    }

    static func visible(_ items: [TranscriptItem]) -> [TranscriptItem] { droppingCompactionParts(droppingDeniedSteps(items)) }

    /// Rule: a compaction the agent marked is its one row, not also the mark, the harness's own card, the
    /// turn ends around it and what the agent was told. A mark that led to none leaves nothing. The end
    /// of a compaction the user stopped stays: the work ended there too.
    static func droppingCompactionParts(_ items: [TranscriptItem]) -> [TranscriptItem] {
        var isInside = false
        return items.compactMap { item in
            switch item {
            case .compaction(let compaction):
                isInside = compaction.outcome != .skipped
                return isInside ? item : nil
            case .turnEnd(_, let summary):
                if summary.role == .compaction { isInside = false }
                return summary.role == nil || summary.interrupted ? item : nil
            case .told: return nil
            case .tool(let card):
                if isInside, card.activity == .compacting { return nil }
                return card.dropping { $0.call.name == BridgeTool.readyToCompact.qualifiedName }.map(TranscriptItem.tool)
            default: return item
            }
        }
    }

    /// Rule: a denied call is its record alone, not also the step that failed for it, even among a subagent's.
    static func droppingDeniedSteps(_ items: [TranscriptItem]) -> [TranscriptItem] {
        let denied = Set(items.compactMap { item -> String? in
            if case .approval(let card) = item, card.state == .decided(.deny) { card.approval.call } else { nil }
        })
        guard !denied.isEmpty else { return items }
        return items.compactMap { if case .tool(let card) = $0 { card.dropping { denied.contains($0.call.id) }.map(TranscriptItem.tool) } else { $0 } }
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
        if let read = fileRead(of: card) { return read }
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

    /// Rule: a file read is only its length. nil when the card isn't a finished read, or when the text
    /// isn't the file, as when Claude says the file is empty. Claude numbers each line, and shows the
    /// file's final newline as an empty numbered line, which no editor counts.
    /// Apart from `output(of:)` so a closed card can ask without its output being cleaned.
    public static func fileRead(of card: ToolCard) -> ToolOutput? {
        guard card.activity == .reading, let result = card.result, !result.isError else { return nil }
        let text = result.output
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
        var lineStarts = [text.startIndex]
        var previous: UInt8?
        for index in text.utf8.indices {
            let byte = text.utf8[index]
            // `\r\n` is one Character, and not a newline.
            if byte == UInt8(ascii: "\n"), previous != UInt8(ascii: "\r") { lineStarts.append(text.utf8.index(after: index)) }
            previous = byte
        }
        let hidden = lineStarts.count - shellTail
        guard hidden > 0 else { return .text(text) }
        return .tail(String(text[lineStarts[hidden]...]), hiddenLines: hidden, all: text)
    }

    /// Rule: no terminal escapes, no overwritten progress frames, no runs of blank lines.
    /// One pass over the bytes: an open card's whole output comes through here on every chunk it streams.
    static func cleaned(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var kept: [UInt8] = []
        kept.reserveCapacity(bytes.count + 1)
        var lineStart = 0
        var returns = 0
        var isAfterBlank = true
        func endLine() {
            let isBlank = isBlank(kept[lineStart...])
            if isBlank { kept.removeSubrange(lineStart...) }
            if !isBlank || !isAfterBlank { kept.append(UInt8(ascii: "\n")) }
            isAfterBlank = isBlank
            lineStart = kept.count
            returns = 0
        }
        var next = 0
        while next < bytes.count {
            let byte = bytes[next]
            if byte == 0x1B, let end = endOfEscape(in: bytes, at: next) {
                next = end
                continue
            }
            next += 1
            switch byte {
            case UInt8(ascii: "\r"):
                returns += 1
            case UInt8(ascii: "\n") where returns < 2:
                endLine()
            case UInt8(ascii: "\n"):
                // `\r\r\n` ends no line. Once its `\r\n` is a `\n`, that and the first `\r` are one Character.
                if returns > 2 { kept.removeSubrange(lineStart...) }
                kept += [UInt8(ascii: "\r"), byte]
                returns = 0
            default:
                // What follows a carriage return starts the line over, so a terminal ends up showing the last frame.
                if returns > 0 { kept.removeSubrange(lineStart...) }
                kept.append(byte)
                returns = 0
            }
        }
        endLine()
        // The last line's newline, and the blank line after it.
        kept.removeLast(min(kept.count, isAfterBlank ? 2 : 1))
        return String(decoding: kept, as: UTF8.self)
    }

    private static func isBlank(_ line: ArraySlice<UInt8>) -> Bool {
        guard let mark = line.first(where: { $0 != 0x20 && !(0x09...0x0D).contains($0) }) else { return true }
        // Past ASCII only whole characters can tell, as with a no-break space.
        return mark >= 0x80 && String(decoding: line, as: UTF8.self).allSatisfy(\.isWhitespace)
    }

    /// Where the terminal escape at `start` ends: a CSI sequence (colours, cursor moves), an OSC sequence
    /// (titles, links), or a two- or three-character one. nil when it's malformed or cut short, and stays.
    private static func endOfEscape(in bytes: [UInt8], at start: Int) -> Int? {
        func skip(_ range: ClosedRange<UInt8>, from index: Int) -> Int {
            bytes[index...].firstIndex { !range.contains($0) } ?? bytes.count
        }
        let kind = start + 1
        guard kind < bytes.count else { return nil }
        let intermediates: ClosedRange<UInt8> = 0x20...0x2F
        let last: Int
        let finals: ClosedRange<UInt8>
        switch bytes[kind] {
        case UInt8(ascii: "]"):
            guard let end = bytes[kind...].firstIndex(where: { $0 == 0x07 || $0 == 0x1B }) else { return nil }
            if bytes[end] == 0x07 { return end + 1 }
            (last, finals) = (end + 1, UInt8(ascii: "\\")...UInt8(ascii: "\\"))
        case UInt8(ascii: "["):
            (last, finals) = (skip(intermediates, from: skip(0x30...0x3F, from: kind + 1)), 0x40...0x7E)
        default:
            (last, finals) = (skip(intermediates, from: kind), 0x30...0x7E)
        }
        return last < bytes.count && finals.contains(bytes[last]) ? last + 1 : nil
    }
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

    /// The card without the calls that match, at any depth; nil when it is one of them.
    fileprivate func dropping(_ matches: (ToolCard) -> Bool) -> ToolCard? {
        guard !matches(self) else { return nil }
        guard !children.isEmpty else { return self }
        var kept = self
        kept.children = children.compactMap { $0.dropping(matches) }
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
