import Foundation

/// One row that holds the search text. `target` is the call, inside `row`, that holds it when the
/// row is a tool call and the text is in a subagent's call under it; otherwise it is `row`.
public struct SearchMatch: Hashable, Sendable {
    public let row: String
    public let target: String
}

/// Finds text across a transcript's data, not the rows a lazy list happens to have drawn.
public enum TranscriptSearch {
    /// Every row with the text, oldest first, once each. Ignores case and accents.
    @concurrent public static func matches(in items: [TranscriptItem], for query: String) async -> [SearchMatch] {
        find(query, in: items)
    }

    static func find(_ query: String, in items: [TranscriptItem]) -> [SearchMatch] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        // A match in a step the transcript leaves out would lead nowhere.
        return OutputFilter.visible(items).compactMap { item in
            switch item {
            case .tool(let card):
                firstCard(holding: query, in: card).map { SearchMatch(row: item.id, target: $0.call.id) }
            default:
                text(of: item).contains { holds($0, query) } ? SearchMatch(row: item.id, target: item.id) : nil
            }
        }
    }

    private static func holds(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func firstCard(holding query: String, in card: ToolCard) -> ToolCard? {
        if holds(card.call.name, query) || holds(card.call.summary, query)
            || holds(card.result?.output ?? card.output, query) { return card }
        for child in card.children { if let found = firstCard(holding: query, in: child) { return found } }
        return nil
    }

    /// What each kind of row shows a reader, in pieces so a match can't span two of them.
    private static func text(of item: TranscriptItem) -> [String] {
        switch item {
        case .user(_, let text, _), .assistant(_, let text, _), .reasoning(_, let text, _), .notice(_, let text), .told(_, let text):
            [text]
        case .failure(_, let message): [message]
        case .approval(let card):
            [card.approval.tool, card.approval.summary, card.approval.detail, card.approval.note].compactMap { $0 }
        case .question(let card):
            questionText(card)
        case .plan(let card): [card.plan.text]
        case .handoff(_, let handoff): [handoff.message]
        case .compaction(let compaction): [compaction.title, compaction.failure, compaction.notes.keep, compaction.notes.next].compactMap { $0 }
        case .tool, .turnEnd, .unknown: []
        }
    }

    private static func questionText(_ card: QuestionCard) -> [String] {
        let questions = card.question.items.flatMap { [$0.header, $0.prompt] + $0.options.flatMap { [$0.label, $0.detail] } }
        guard case .answered(let answers) = card.state else { return questions }
        return questions + card.question.answered(answers).compactMap(\.answer)
    }
}

/// The Find bar's state for one agent's pane: what was asked, what matched, and which match is current.
@MainActor @Observable
public final class TranscriptFind {
    public private(set) var isOpen = false
    public var query = ""
    public private(set) var matches: [SearchMatch] = []
    public private(set) var currentIndex: Int?
    /// Counts each time the current match changes by the reader's doing, so the pane scrolls to it.
    /// A streaming update that leaves the current match where it is doesn't count.
    public private(set) var navigations = 0
    /// Counts requests for the keyboard in the field, as ⌘F while the bar is already open.
    public private(set) var focusRequests = 0
    private var claimedFocusRequest = 0
    /// The query the matches are for.
    private var answered: String?
    /// The newest rows waiting to be searched.
    private var waiting: [TranscriptItem]?
    private var isSearching = false

    public init() {}

    public var current: SearchMatch? { currentIndex.map { matches[$0] } }

    public var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// "3 of 12", "No results", or nothing before anything is typed.
    public var summary: String {
        guard hasQuery else { return "" }
        guard let currentIndex else { return answered == query ? "No results" : "" }
        return "\(currentIndex + 1) of \(matches.count)"
    }

    public func open() {
        isOpen = true
        focusRequests += 1
    }

    public func close() {
        isOpen = false
        matches = []
        currentIndex = nil
        answered = nil
    }

    /// True once for each request, so a bar drawn again later doesn't take the keyboard back.
    public func claimFocusRequest() -> Bool {
        guard claimedFocusRequest != focusRequests else { return false }
        claimedFocusRequest = focusRequests
        return true
    }

    /// Searches these rows for the current query. One search runs at a time and the newest rows wait
    /// for it, so a reply that streams faster than a search can't keep restarting it.
    public func search(_ items: [TranscriptItem]) {
        waiting = items
        guard !isSearching else { return }
        isSearching = true
        Task {
            while let items = waiting, isOpen {
                waiting = nil
                let searched = query
                apply(await TranscriptSearch.matches(in: items, for: searched), for: searched)
            }
            waiting = nil
            isSearching = false
        }
    }

    /// Later in the transcript, wrapping to the first.
    public func next() { step(1) }

    /// Earlier in the transcript, wrapping to the last.
    public func previous() { step(-1) }

    private func step(_ direction: Int) {
        guard !matches.isEmpty else { return }
        currentIndex = ((currentIndex ?? (direction > 0 ? -1 : 0)) + direction + matches.count) % matches.count
        navigations += 1
    }

    /// Takes a search's result. One for an older query is dropped. Stays on the current row while it
    /// still matches, so output arriving doesn't move the reader; a new search starts at the newest
    /// match, where a long session's reader most likely is.
    public func apply(_ found: [SearchMatch], for searched: String) {
        guard searched == query, isOpen else { return }
        let previous = answered == searched ? current : nil
        matches = found
        answered = searched
        if let previous, let kept = found.firstIndex(where: { $0.row == previous.row }) {
            currentIndex = kept
        } else {
            currentIndex = found.indices.last
            if currentIndex != nil { navigations += 1 }
        }
    }
}
