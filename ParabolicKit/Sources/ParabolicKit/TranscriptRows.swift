import CoreGraphics

/// How tall each row of a transcript is: as drawn, or measured out of sight, or a guess until then.
public struct RowHeights<Content: Equatable> {
    private struct Measurement {
        let content: Content
        let height: CGFloat
    }

    private var measured: [String: Measurement] = [:]
    /// Those of an earlier width too, which are better than a guess.
    private var known: [String: CGFloat] = [:]
    private let guess: CGFloat

    public init(guess: CGFloat) { self.guess = guess }

    /// The height to leave for a row that isn't drawn.
    public func height(of row: String) -> CGFloat { known[row] ?? guess }

    public mutating func measured(_ row: String, _ content: Content, height: CGFloat) {
        measured[row] = Measurement(content: content, height: height)
        known[row] = height
    }

    /// The width or the type changed, so every row has to be measured again.
    public mutating func forget() { measured = [:] }

    public func isMeasured(_ row: String, _ content: Content) -> Bool { measured[row]?.content == content }
}

/// Where the rows of a transcript are, from top to bottom. When any of them changes height, the first
/// one on screen stays where it is and those above it move, so the reader sees nothing move and the
/// scroll, which may be under way, needn't be touched. That leaves a gap at the top, or a shortfall.
public struct RowColumn: Equatable, Sendable {
    public private(set) var tops: [CGFloat] = []
    private var bottoms: [CGFloat] = []
    private var rows: [String] = []

    public init() {}

    /// What's empty above the first row, or, below zero, how much of the column is out of reach.
    public var gap: CGFloat { tops.first ?? 0 }
    public var height: CGFloat { bottoms.last ?? 0 }

    /// The column with these rows, this tall, while the screen begins at `screenTop`.
    public func laidOut(_ rows: [String], heights: [CGFloat], screenTop: CGFloat) -> RowColumn {
        var next = RowColumn()
        next.rows = rows
        var top: CGFloat = 0
        for height in heights {
            next.tops.append(top)
            top += height
            next.bottoms.append(top)
        }
        guard let (before, after) = held(at: screenTop, in: rows) else { return next }
        next.move(by: tops[before] - next.tops[after])
        return next
    }

    /// The first row on screen, or the nearest one above it that is still there, by its place in this
    /// column and among `next`. Rows can come and go above it, as when raw output is shown.
    private func held(at screenTop: CGFloat, in next: [String]) -> (Int, Int)? {
        guard !rows.isEmpty, !next.isEmpty else { return nil }
        let first = bottoms.firstIndex { $0 > screenTop } ?? rows.count - 1
        if next.indices.contains(first), next[first] == rows[first] { return (first, first) }
        let places = Dictionary(next.enumerated().map { ($1, $0) }) { first, _ in first }
        for before in (0...first).reversed() {
            if let after = places[rows[before]] { return (before, after) }
        }
        return nil
    }

    /// The rows between these two heights.
    public func range(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
        let first = bottoms.firstIndex { $0 > top } ?? tops.count
        let end = tops[first...].firstIndex { $0 >= bottom } ?? tops.count
        return first..<end
    }

    /// Puts the first row at the top, and returns how far that moves every row.
    public mutating func closeGap() -> CGFloat {
        let change = -gap
        move(by: change)
        return change
    }

    private mutating func move(by distance: CGFloat) {
        guard distance != 0 else { return }
        for i in tops.indices {
            tops[i] += distance
            bottoms[i] += distance
        }
    }
}
