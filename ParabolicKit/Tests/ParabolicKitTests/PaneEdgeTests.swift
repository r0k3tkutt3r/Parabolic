import CoreGraphics
import Testing
@testable import ParabolicKit

@Suite struct PaneEdgeTests {
    private func edges(_ layout: PaneLayout) -> [CGRectEdge?] {
        layout.panes.map { layout.edge(of: $0.id) }
    }

    @Test func aLonePaneCameFromNoEdge() {
        #expect(edges(PaneLayout()) == [nil])
    }

    @Test func aPaneSplitOffComesFromTheSideItWasSplitOn() {
        var right = PaneLayout()
        right.split(.row, content: .newChat(folder: nil))
        #expect(edges(right) == [.minXEdge, .maxXEdge])
        var down = PaneLayout()
        down.split(.column, content: .newChat(folder: nil))
        #expect(edges(down) == [.minYEdge, .maxYEdge])
    }

    @Test func aNestedPaneGoesByItsOwnSplit() {
        var layout = PaneLayout()
        layout.split(.row, content: .newChat(folder: nil))
        layout.split(.column, content: .newChat(folder: nil))
        #expect(edges(layout) == [.minXEdge, .minYEdge, .maxYEdge])
    }
}
