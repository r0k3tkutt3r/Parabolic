import SwiftUI
import Synchronization
import ParabolicKit

/// Which of a transcript's rows are drawn, how tall they all are, and where. What isn't marked ignored
/// decides what is drawn; the rest changes while rows are laid out, which must not lay them out again.
@Observable final class RowLedger {
    /// Guesses run high: a gap left at the top is only empty, where a shortfall would be rows out of reach.
    @ObservationIgnored var heights = RowHeights<RowContext.Line>(guess: 800)
    @ObservationIgnored let place = RowPlace()
    /// The rows near the screen.
    private(set) var window = 0..<0
    /// What rows hold open, and in which row. Such a row stays drawn, as one drawn again starts closed.
    fileprivate(set) var open: [UUID: String] = [:]
    private(set) var revision = 0

    /// Uses the heights measured since.
    func update() { revision += 1 }

    /// Closes the gap that heights learned since have left at the top. Returns whether there was one, as
    /// the scroll has to go with it.
    func closeGap() -> Bool {
        let closed = place.state.withLock { state in
            guard abs(state.column.gap) > 0.5 else { return false }
            state.screenTop += state.column.closeGap()
            return true
        }
        if closed { revision += 1 }
        return closed
    }

    /// Moves the window when the screen nears its edge, to a bit further than that so it doesn't move on
    /// every frame. Rows as well as distance, since a row still to be drawn may be far shorter than guessed.
    func look() {
        let (needed, wider) = place.state.withLock { state in
            let top = state.screenTop, screen = max(state.screenHeight, 400)
            func rows(_ screens: CGFloat, _ spare: Int) -> Range<Int> {
                let rows = state.column.range(from: top - screens * screen, to: top + (1 + screens) * screen)
                return max(rows.lowerBound - spare, 0)..<min(rows.upperBound + spare, state.column.tops.count)
            }
            return (rows(1, 4), rows(2, 12))
        }
        if window.lowerBound > needed.lowerBound || window.upperBound < needed.upperBound { window = wider }
    }
}

/// Where a transcript's rows are, and where the screen is among them. Locked, as SwiftUI may lay views
/// out off the main thread.
nonisolated final class RowPlace: Sendable {
    struct State {
        var column = RowColumn()
        var screenTop: CGFloat = 0
        var screenHeight: CGFloat = 0
    }

    let state = Mutex(State())
}

/// A transcript's lines, by reference: SwiftUI would compare two arrays of them row by row, on every word
/// of a reply.
final class TranscriptLines {
    let all: [RowContext.Line]
    init(_ all: [RowContext.Line]) { self.all = all }
}

/// The rows of a transcript. Only those near the screen are drawn, and the rest are left as empty space of
/// exactly their height. A lazy stack forgets the heights of rows it has let go and guesses them again,
/// which moves the text under a reader who is scrolling.
struct TranscriptRows: View {
    let lines: TranscriptLines
    let keyTargetID: String?
    /// A row to draw wherever it is.
    let wanted: String?
    let revealed: (TranscriptEntry) -> RevealTarget?
    let ledger: RowLedger

    /// The newest rows are drawn wherever the reader is, so a transcript can't open blank.
    private static let alwaysDrawn = 20

    private struct Drawn: Identifiable {
        let index: Int
        let id: String
    }

    private var drawn: [Drawn] {
        let lines = lines.all
        let tail = max(lines.count - Self.alwaysDrawn, 0)..<lines.count
        let window = ledger.window.clamped(to: lines.indices)
        var kept = Set(ledger.open.values)
        if let wanted { kept.insert(wanted) }
        return lines.indices.filter { index in
            tail.contains(index) || window.contains(index) || (!kept.isEmpty && kept.contains(lines[index].id))
        }.map { Drawn(index: $0, id: lines[$0].id) }
    }

    var body: some View {
        let _ = ledger.revision
        RowStack(place: ledger.place, rows: lines.all.map(\.id), heights: lines.all.map { ledger.heights.height(of: $0.id) }) {
            ForEach(drawn) { drawn in
                let line = lines.all[drawn.index]
                TranscriptRow(entry: line.entry, context: line.context, isKeyTarget: drawn.id == keyTargetID,
                              revealed: revealed(line.entry))
                    .equatable()
                    .environment(\.rowKeeper, RowKeeper(row: drawn.id, ledger: ledger))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                        ledger.heights.measured(line.id, line, height: height)
                        ledger.look()
                    }
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                    .layoutValue(key: RowIndex.self, value: drawn.index)
            }
        }
        .scrollTargetLayout()
    }
}

private nonisolated struct RowIndex: LayoutValueKey {
    static let defaultValue = 0
}

/// Stacks a transcript's rows as `RowColumn` says, with room for those that aren't drawn.
private nonisolated struct RowStack: SwiftUI.Layout {
    let place: RowPlace
    let rows: [String]
    /// Of every row. A drawn one's own height is used instead.
    let heights: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: max(column(proposal.width, subviews).height, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        let column = column(bounds.width, subviews)
        place.state.withLock { $0.column = column }
        for subview in subviews {
            // A row on its way out may be past the end.
            let top = column.tops.indices.contains(subview[RowIndex.self]) ? column.tops[subview[RowIndex.self]] : column.height
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func column(_ width: CGFloat?, _ subviews: SwiftUI.LayoutSubviews) -> RowColumn {
        var heights = heights
        for subview in subviews where heights.indices.contains(subview[RowIndex.self]) {
            heights[subview[RowIndex.self]] = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        return place.state.withLock { $0.column.laidOut(rows, heights: heights, screenTop: $0.screenTop) }
    }
}

/// Keeps a row drawn while something in it is open.
struct RowKeeper: Equatable {
    let row: String
    let ledger: RowLedger

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.row == rhs.row && lhs.ledger === rhs.ledger }
}

extension EnvironmentValues {
    /// Set for a row on the page, not for one being measured.
    @Entry var rowKeeper: RowKeeper?
}

/// Tells the row around a disclosure whether it is open.
struct KeepsRowDrawn: ViewModifier {
    let isExpanded: Bool
    @State private var id = UUID()
    @Environment(\.rowKeeper) private var keeper

    func body(content: Content) -> some View {
        content
            .onChange(of: isExpanded, initial: true) {
                if let keeper, isExpanded || keeper.ledger.open[id] != nil {
                    keeper.ledger.open[id] = isExpanded ? keeper.row : nil
                }
            }
            .onDisappear {
                if let keeper, keeper.ledger.open[id] != nil { keeper.ledger.open[id] = nil }
            }
    }
}

/// Lays rows out where they take no room, to learn their heights. A few at a time, so a long chat doesn't
/// hold up the app as it opens.
struct RowMeasurer: View {
    let lines: TranscriptLines
    let raw: Bool
    let ledger: RowLedger
    let isScrolling: Bool
    /// The gap at the top was closed, and the scroll has to follow.
    let closedGap: () -> Void
    @State private var measuring: [Int] = []
    @State private var width: CGFloat = 0
    @Environment(\.typography) private var type

    private struct Page: Equatable {
        let width: CGFloat
        let type: Typography
        let raw: Bool
    }

    private struct Pass: Equatable {
        let page: Page
        let count: Int
        let isScrolling: Bool
    }

    private static let batch = 4

    private var count: Int { lines.all.count }
    private var page: Page { Page(width: width, type: type, raw: raw) }

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    ForEach(measuring.filter { $0 < count }, id: \.self) { index in
                        let line = lines.all[index]
                        TranscriptRow(entry: line.entry, context: line.context)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) {
                                ledger.heights.measured(line.id, line, height: $0)
                            }
                    }
                }
                .hidden()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: page) { ledger.heights.forget() }
            .task(id: Pass(page: page, count: count, isScrolling: isScrolling)) { await measure() }
    }

    private func measure() async {
        // A scroll under way gets every frame.
        guard width > 0, !isScrolling else { return }
        // Not at every step of a window being resized.
        try? await Task.sleep(for: .milliseconds(60))
        // From the end, where the reader starts.
        var next = count - 1
        while !Task.isCancelled, next >= 0 {
            var batch: [Int] = []
            while next >= 0, batch.count < Self.batch {
                let line = lines.all[next]
                if !ledger.heights.isMeasured(line.id, line) { batch.append(next) }
                next -= 1
            }
            guard !batch.isEmpty else { break }
            measuring = batch
            // Longer than a frame, so what the user does meanwhile gets its turn.
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard !Task.isCancelled else { return }
        if !measuring.isEmpty {
            measuring = []
            ledger.update()
            // The gap is there once they have been laid out again.
            try? await Task.sleep(for: .milliseconds(20))
        }
        if !Task.isCancelled, ledger.closeGap() { closedGap() }
    }
}
