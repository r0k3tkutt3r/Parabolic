import Foundation

/// The places in a list of changed files that "next change" and "previous change" stop at: each
/// hunk, and each file that has none to show (a binary file, a new mode). Pure position math, so
/// moving never touches Git.
public struct DiffOutline: Equatable, Sendable {
    public struct Stop: Hashable, Sendable {
        public let file: FileDiff.ID
        /// nil for a file with no hunks.
        public let hunk: Int?
        /// The id of the row the view draws for it.
        public var id: String { hunk.map { "\(file)#\($0)" } ?? file }
    }

    /// Where the top of the view is: inside a hunk, or on a file's header or notes (`hunk` nil).
    /// `atStart` is true when the top edge is the hunk's own header, or the file's.
    public struct Cursor: Equatable, Sendable {
        public let file: FileDiff.ID
        public let hunk: Int?
        public let atStart: Bool
        public init(file: FileDiff.ID, hunk: Int?, atStart: Bool) {
            self.file = file; self.hunk = hunk; self.atStart = atStart
        }
        /// The place a stop puts the top of the view.
        public init(_ stop: Stop) { self.init(file: stop.file, hunk: stop.hunk, atStart: true) }
        /// The id of the header row this place is under.
        public var headerID: String { Stop(file: file, hunk: hunk).id }
    }

    public let files: [FileDiff.ID]
    public let stops: [Stop]

    public init(files list: [FileDiff]) {
        files = list.map(\.id)
        stops = list.flatMap { file -> [Stop] in
            guard case .hunks(let hunks) = file.body, !hunks.isEmpty else { return [Stop(file: file.id, hunk: nil)] }
            return hunks.indices.map { Stop(file: file.id, hunk: $0) }
        }
    }

    /// Where to move from: the place last moved to while its header is still on screen, since a
    /// stop near the end can't reach the top; otherwise the top row.
    public static func cursor(top: Cursor?, landed: Cursor?, visible: Set<String>) -> Cursor? {
        if let landed, visible.contains(landed.headerID) { landed } else { top }
    }

    /// Orders positions: a file's header sorts before its hunks.
    private func key(file: FileDiff.ID, hunk: Int?) -> (Int, Int)? {
        files.firstIndex(of: file).map { ($0, hunk ?? -1) }
    }

    private func key(_ stop: Stop) -> (Int, Int) { key(file: stop.file, hunk: stop.hunk) ?? (0, 0) }

    private static func precedes(_ a: (Int, Int), _ b: (Int, Int)) -> Bool { a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }

    /// The first stop below the cursor, or the first of all when the cursor isn't in these files.
    public func next(from cursor: Cursor?) -> Stop? {
        guard let cursor, let here = key(file: cursor.file, hunk: cursor.hunk) else { return stops.first }
        return stops.first { Self.precedes(here, key($0)) }
    }

    /// The stop the cursor is inside, when it is below its start; otherwise the one before.
    public func previous(from cursor: Cursor?) -> Stop? {
        guard let cursor, let here = key(file: cursor.file, hunk: cursor.hunk) else { return stops.last }
        return stops.last { stop in
            let there = key(stop)
            return Self.precedes(there, here) || (!cursor.atStart && there == here)
        }
    }

    /// The 1-based position of a file, for "2 of 7".
    public func position(of file: FileDiff.ID?) -> Int? {
        file.flatMap { files.firstIndex(of: $0) }.map { $0 + 1 }
    }

    /// The file `offset` places from this one, nil past either end.
    public func file(_ offset: Int, from file: FileDiff.ID?) -> FileDiff.ID? {
        let index = file.flatMap { files.firstIndex(of: $0) } ?? (offset > 0 ? -1 : files.count)
        return files.indices.contains(index + offset) ? files[index + offset] : nil
    }
}
