import Foundation

/// The files one turn's finished edits wrote, read from the transcript. It lists what editing calls
/// reported, so a file a shell command wrote isn't in it.
public struct TurnChanges: Equatable, Sendable {
    public struct File: Equatable, Sendable, Identifiable {
        /// As the harness named it.
        public let path: String
        /// Lines added and removed, summed over the turn's edits; nil when any of them didn't come
        /// with a diff to count.
        public var counts: Counts?
        public var id: String { path }
    }

    public struct Counts: Equatable, Sendable {
        public var additions: Int
        public var deletions: Int
        public init(additions: Int, deletions: Int) { self.additions = additions; self.deletions = deletions }
    }

    /// Kept as cards, so their input is decoded only when a row is drawn, not on every delta.
    private let edits: [ToolCard]

    /// The changes of each turn that wrote something, keyed by the id of the row that ends it.
    public static func byEndRow(of entries: [TranscriptEntry]) -> [String: TurnChanges] {
        var turns: [String: TurnChanges] = [:]
        var edits: [ToolCard] = []
        func collect(_ card: ToolCard) {
            if card.activity == .editing, card.result?.isError == false { edits.append(card) }
            card.children.forEach(collect)
        }
        func visit(_ entry: TranscriptEntry) {
            switch entry {
            case .item(.tool(let card)): collect(card)
            case .toolGroup(let cards), .planUpdates(let cards): cards.forEach(collect)
            case .steps(let steps): steps.entries.forEach(visit)
            case .item(.turnEnd), .item(.failure):
                if !edits.isEmpty { turns[entry.id] = TurnChanges(edits: edits) }
                edits = []
            default: break
            }
        }
        entries.forEach(visit)
        return turns
    }

    /// In the order the turn first wrote them.
    public var files: [File] {
        var files: [File] = []
        var positions: [String: Int] = [:]
        for card in edits {
            for (path, counts) in Self.writes(card.call) {
                if let i = positions[path] {
                    files[i].counts = files[i].counts.flatMap { sofar in
                        counts.map { Counts(additions: sofar.additions + $0.additions, deletions: sofar.deletions + $0.deletions) }
                    }
                } else {
                    positions[path] = files.count
                    files.append(File(path: path, counts: counts))
                }
            }
        }
        return files
    }

    /// What to call a file in the list: its name, with its folder when another file shares the name.
    public static func label(_ file: File, among files: [File]) -> (name: String, folder: String?) {
        let path = file.path as NSString
        let name = path.lastPathComponent
        let isShared = files.contains { $0.path != file.path && ($0.path as NSString).lastPathComponent == name }
        let folder = (path.deletingLastPathComponent as NSString).lastPathComponent
        return (name, isShared && !folder.isEmpty ? folder : nil)
    }

    private static func writes(_ call: ToolCall) -> [(String, Counts?)] {
        // Codex names each file with its diff. Claude names one path and reports no diff.
        if case .array(let changes) = call.input {
            return changes.compactMap { change in
                change["path"]?.string.map { ($0, counts(change["diff"]?.string, kind: change["kind"]?.string)) }
            }
        }
        return call.editedPaths.map { ($0, nil) }
    }

    /// An added or deleted file's diff is its whole text; an updated one's is hunks.
    private static func counts(_ diff: String?, kind: String?) -> Counts? {
        guard let diff, !diff.isEmpty else { return nil }
        var lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        switch kind {
        case "add": return Counts(additions: lines.count, deletions: 0)
        case "delete": return Counts(additions: 0, deletions: lines.count)
        default:
            var counts = Counts(additions: 0, deletions: 0)
            var inHunk = false
            for line in lines {
                if line.hasPrefix("@@") {
                    inHunk = true
                } else if inHunk, line.hasPrefix("+") {
                    counts.additions += 1
                } else if inHunk, line.hasPrefix("-") {
                    counts.deletions += 1
                }
            }
            return inHunk ? counts : nil
        }
    }
}
