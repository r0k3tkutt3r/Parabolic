import Foundation

/// A turn's routine steps folded into one row. Its id is its first entry's, so it keeps its place
/// in a lazy list, and its disclosure state, as steps join it.
public struct StepRun: Hashable, Sendable {
    /// Tool, repeated-tool, plan-update and allowed-approval entries, oldest first.
    public let entries: [TranscriptEntry]

    init?(_ entries: [TranscriptEntry]) {
        guard !entries.isEmpty else { return nil }
        self.entries = entries
    }

    public var id: String { "steps-\(entries[0].id)" }

    /// The top-level calls it holds. Plan bookkeeping and a subagent's own calls aren't counted.
    public var stepCount: Int { cards.count { !$0.isBookkeeping } }

    /// Distinct files its calls wrote.
    public var filesChanged: Int {
        var paths: Set<String> = []
        func collect(_ card: ToolCard) {
            paths.formUnion(card.call.editedPaths)
            card.children.forEach(collect)
        }
        cards.forEach(collect)
        return paths.count
    }

    /// "6 steps · 2 files changed". The events carry no times, so there is no duration to add.
    public var summary: String {
        var parts = ["\(stepCount) \(stepCount == 1 ? "step" : "steps")"]
        let files = filesChanged
        if files > 0 { parts.append("\(files) \(files == 1 ? "file" : "files") changed") }
        return parts.joined(separator: " · ")
    }

    /// Whether the call with this id, however deeply nested, or the approval row with it is one of
    /// the run's.
    public func contains(card id: String) -> Bool {
        cards.contains { $0.holds(call: id) } || entries.contains { $0.contains(item: id) }
    }

    private var cards: [ToolCard] {
        entries.flatMap { entry -> [ToolCard] in
            switch entry {
            case .item(.tool(let card)): [card]
            case .toolGroup(let cards), .planUpdates(let cards): cards
            default: []
            }
        }
    }
}
