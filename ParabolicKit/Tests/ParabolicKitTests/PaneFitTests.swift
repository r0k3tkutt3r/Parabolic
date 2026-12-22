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

    private func agents(numberedBy layout: PaneLayout, in size: CGSize?) -> [AgentID?] {
        layout.numbered(in: size).map(\.agent)
    }

    @Test func panesAreNumberedTopToBottomThenLeftToRight() {
        // Split right, then down, then down from the first: the tree holds A D B C.
        var layout = row(a, b)
        layout.split(.column, content: .agent(c))
        layout.focus(index: 0)
        layout.split(.column, content: .agent(d))
        #expect(layout.panes.map(\.agent) == [a, d, b, c])
        #expect(agents(numberedBy: layout, in: nil) == [a, b, d, c])
        layout.focus(index: 1)
        #expect(layout.focusedAgent == b)
    }

    @Test func numbersFollowTheArrangementOnScreen() {
        var layout = row(a, b)
        layout.split(.column, content: .agent(c))
        #expect(agents(numberedBy: layout, in: CGSize(width: 900, height: 700)) == [a, b, c])
        // Too narrow for two columns, so the three are stacked.
        #expect(agents(numberedBy: layout, in: CGSize(width: 300, height: 900)) == [a, b, c])
        // One column for A and one for B above C: B's top is level with A's.
        let columns = row(a, b, c)
        #expect(agents(numberedBy: columns, in: CGSize(width: 566, height: 456)) == [a, b, c])
    }

    @Test func splittingIsRefusedWithoutRoomForItAsAsked() {
        let layout = PaneLayout(.agent(a))
        let size = CGSize(width: 500, height: 500)
        #expect(layout.splitRefusal(.row, in: size) == .noRoom)
        #expect(layout.splitRefusal(.column, in: size) == nil)
        #expect(layout.splitRefusal(.row, in: nil) == nil, "a size not yet measured refuses nothing")
        var full = row(a, b, c)
        for _ in 0..<5 { full.split(.row, content: .agent(d)) }
        #expect(full.splitRefusal(.column, in: CGSize(width: 4000, height: 4000)) == .paneLimit)
    }

    @Test func openingForAnAgentFindsAPlaceThatFitsOrSaysThereIsNone() {
        // 500 wide has room for one column only, so what would go beside goes below.
        var narrow = PaneLayout(.agent(a))
        let size = CGSize(width: 500, height: 500)
        #expect(narrow.open(.diff(folder: URL(filePath: "/p")), beside: a, in: size) == nil)
        #expect(frames(narrow, size, a)[0].width == 500)
        let before = narrow
        #expect(narrow.open(.terminal(a), beside: a, in: size) == .noRoom)
        #expect(narrow == before)
        #expect(narrow.open(.diff(folder: URL(filePath: "/p")), beside: a, in: size) == nil, "already on screen")

        var wide = PaneLayout(.agent(a))
        let large = CGSize(width: 1000, height: 500)
        #expect(wide.open(.agent(b), beside: a, in: large) == nil)
        #expect(frames(wide, large, b)[0].minX > 0, "beside, when there's width for it")
        #expect(wide.open(.agent(c), beside: a, in: large) == nil)
        #expect(wide.open(.agent(d), beside: a, in: large) == nil)
        #expect(wide.panes.count == 4 && meetsMinimum(wide, large))
        #expect(frames(wide, large, a, b, c, d).map(\.width) == [497, 497, 497, 497], "a two by two")
    }

    @Test func aPaneWithAColumnToItselfIsSplitFirst() {
        var layout = row(a, b)
        layout.split(.column, content: .agent(c))
        #expect(layout.open(.agent(d), beside: b) == nil)
        #expect(layout.panes.map(\.agent) == [a, d, b, c])
    }

    private let grid = CGSize(width: 906, height: 600)

    private func widths(_ layout: PaneLayout, _ size: CGSize? = nil) -> [CGFloat] {
        let frames = layout.frames(in: size ?? grid)
        return layout.panes.map { frames[$0.id]!.width.rounded() }
    }

    private func dragged(_ layout: PaneLayout, divider index: Int = 0, to position: CGFloat) -> PaneLayout {
        var layout = layout
        layout.move(layout.arrangement(in: grid).dividers[index], to: position, in: grid)
        return layout
    }

    @Test func draggingADividerResizesItsNeighboursAndStopsAtTheirMinimum() {
        let three = row(a, b, c)
        #expect(widths(three) == [298, 298, 298])
        #expect(widths(dragged(row(a, b), to: 603)) == [600, 300])
        #expect(widths(dragged(row(a, b), to: 5_000)) == [630, 270])
        #expect(widths(dragged(row(a, b), to: 0)) == [270, 630])
        // The third pane keeps its width: only the two sides of the divider trade.
        #expect(widths(dragged(three, to: 281)) == [278, 318, 298])
    }

    @Test func sizesAreProportionsThatNeverGoUnderTheMinimum() {
        let layout = dragged(row(a, b), to: 603)
        #expect(widths(layout, CGSize(width: 1506, height: 600)) == [1000, 500])
        #expect(widths(layout, CGSize(width: 606, height: 600)) == [330, 270])
        // Stacked in a narrow window the parts are equal, and they come back when it widens.
        let stacked = layout.arrangement(in: CGSize(width: 400, height: 606))
        #expect(stacked.frames.values.map(\.height) == [300, 300] && stacked.dividers.isEmpty)
        #expect(widths(layout) == [600, 300])
    }

    @Test func evenningASplitAndSavingIt() throws {
        var layout = dragged(row(a, b), to: 603)
        let saved = try JSONDecoder().decode(PaneLayout.self, from: JSONEncoder().encode(layout))
        #expect(saved == layout && widths(saved) == [600, 300])
        layout.evenOut(layout.arrangement(in: grid).dividers[0])
        #expect(widths(layout) == [450, 450])
    }

    @Test func aLayoutSavedBeforeSizesLoadsAsEqualParts() throws {
        let saved = try JSONEncoder().encode(row(a, b))
        #expect(!String(decoding: saved, as: UTF8.self).contains("shares"))
        #expect(widths(try JSONDecoder().decode(PaneLayout.self, from: saved)) == [450, 450])
    }

    @Test func openingAndClosingKeepTheOthersProportions() {
        var layout = dragged(row(a, b), to: 603)
        layout.split(.row, content: .agent(c))
        // b's and c's: an average part for the newcomer, two to one for those there.
        #expect(widths(layout, CGSize(width: 1362, height: 600)) == [600, 300, 450])
        layout.close(layout.focused.id)
        #expect(widths(layout) == [600, 300])

        // Closing what's beside a nested split lifts its panes into the row, dividing its part.
        var nested = dragged(row(a, b), to: 603)
        nested.split(.column, content: .agent(c))
        nested.split(.row, content: .agent(d))
        nested.focus(index: 1)
        #expect(nested.focusedAgent == b)
        nested.close(nested.focused.id)
        #expect(widths(nested, CGSize(width: 1812, height: 600)) == [1200, 300, 300])
    }

    @Test func aDividerInANestedSplitStopsAtThePanesItWouldSqueeze() {
        var layout = row(a, b)
        layout.split(.row, content: .agent(c))
        layout.focus(index: 0)
        layout.split(.column, content: .agent(d))
        let dividers = layout.arrangement(in: grid).dividers
        #expect(dividers.map(\.axis) == [.column, .row, .row])
        // The column of a and d and pane b each keep 270.
        #expect(dividers[1].range.lowerBound == 273 && dividers[1].range.upperBound == 329)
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
