import CoreGraphics
import Foundation
import Testing
@testable import ParabolicKit

@Suite struct PaneFitTests {
    private let a = AgentID(), b = AgentID(), c = AgentID(), d = AgentID()

    private func row(_ agents: AgentID...) -> PaneLayout {
        var layout = PaneLayout(.agent(agents[0]))
        for agent in agents.dropFirst() { layout.split(.row, content: .agent(agent)) }
        return layout
    }

    /// The frames of the agents' panes, in the order given.
    private func frames(_ layout: PaneLayout, _ size: CGSize, _ agents: AgentID...) -> [CGRect] {
        let frames = layout.frames(in: size)
        return agents.map { agent in frames[layout.panes.first { $0.agent == agent }!.id]! }
    }

    private func meetsMinimum(_ layout: PaneLayout, _ size: CGSize) -> Bool {
        layout.frames(in: size).values.allSatisfy {
            $0.width >= PaneLayout.minPaneSize.width && $0.height >= PaneLayout.minPaneSize.height
        }
    }

    @Test func aWideWindowShowsTheSavedArrangement() {
        #expect(frames(row(a, b), CGSize(width: 606, height: 400), a, b)
            == [CGRect(x: 0, y: 0, width: 300, height: 400), CGRect(x: 306, y: 0, width: 300, height: 400)])
    }

    @Test func sideBySidePanesStackWhenTooNarrowAndComeBackWhenWidened() {
        let layout = row(a, b)
        #expect(frames(layout, CGSize(width: 500, height: 456), a, b)
            == [CGRect(x: 0, y: 0, width: 500, height: 225), CGRect(x: 0, y: 231, width: 500, height: 225)])
        #expect(frames(layout, CGSize(width: 606, height: 456), a, b)[1].minX == 306)
    }

    @Test func panesTooManyToStackRegroupIntoColumnsInReadingOrder() {
        let layout = row(a, b, c)
        let size = CGSize(width: 566, height: 456)
        #expect(meetsMinimum(layout, size))
        let placed = frames(layout, size, a, b, c)
        #expect(placed[0] == CGRect(x: 0, y: 0, width: 280, height: 456), "the first keeps a column to itself")
        #expect(placed[1].minX == 286 && placed[2].minX == 286 && placed[2].minY > placed[1].minY)
    }

    @Test func aTwoByTwoKeepsItsShapeInTheSmallestWindow() {
        var layout = row(a, b)
        layout.split(.column, content: .agent(c))
        layout.focus(index: 0)
        layout.split(.column, content: .agent(d))
        // 820 wide less the sidebar and padding, 520 tall less the toolbar and padding.
        let size = CGSize(width: 548, height: 456)
        #expect(meetsMinimum(layout, size))
        #expect(frames(layout, size, a, d, b, c).map(\.minX) == [0, 0, 277, 277])
    }

    @Test func whenNothingFitsEveryPaneStillGetsAsMuchAsItCan() {
        var layout = row(a, b, c)
        layout.split(.row, content: .agent(d))
        let placed = layout.frames(in: CGSize(width: 446, height: 456))
        #expect(placed.count == 4)
        #expect(placed.values.allSatisfy { $0.width == 220 && $0.height == 225 }, "two by two, not four slivers")
    }

    @Test func splittingIsRefusedWithoutRoomForItAsAsked() {
        let layout = PaneLayout(.agent(a))
        let size = CGSize(width: 500, height: 500)
        #expect(layout.splitRefusal(.row, in: size) == .noRoom)
        #expect(layout.splitRefusal(.column, in: size) == nil)
        #expect(layout.splitRefusal(.row, in: nil) == nil, "a size not yet measured refuses nothing")
        var full = row(a, b, c)
        full.split(.row, content: .agent(d))
        #expect(full.splitRefusal(.column, in: CGSize(width: 4000, height: 4000)) == .paneLimit)
    }

    @Test func theSidePanelYieldsBeforePanesAreStacked() {
        let layout = row(a, b)
        // Two panes, their gap and padding, and the panel's least width.
        let needed: CGFloat = 270 * 2 + 6 + 12 + 280
        #expect(!layout.hidesSidePanel(detailWidth: needed, isHidden: false))
        #expect(layout.hidesSidePanel(detailWidth: needed - 20, isHidden: false))
        #expect(layout.hidesSidePanel(detailWidth: needed - 1, isHidden: true), "it returns only with room to spare")
        #expect(!layout.hidesSidePanel(detailWidth: needed - 1, isHidden: false), "so it can't flicker at the edge")
        #expect(!layout.hidesSidePanel(detailWidth: needed, isHidden: true))
        #expect(!PaneLayout(.agent(a)).hidesSidePanel(detailWidth: 740, isHidden: false))
    }
}
