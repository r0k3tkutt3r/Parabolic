import Testing
@testable import ParabolicKit

@Suite struct TranscriptRowsTests {
    @Test func aRowIsMeasuredAgainWhenItOrThePageChanges() {
        var heights = RowHeights<String>(guess: 100)
        #expect(heights.height(of: "row") == 100)
        #expect(!heights.isMeasured("row", "text"))
        heights.measured("row", "text", height: 20)
        #expect(heights.height(of: "row") == 20)
        #expect(heights.isMeasured("row", "text"))
        #expect(!heights.isMeasured("row", "longer text"))
        heights.forget()
        #expect(!heights.isMeasured("row", "text"))
        #expect(heights.height(of: "row") == 20, "the old height is the best guess")
    }

    /// Four rows, 100 tall each, with the third the first on screen.
    private let rows = ["a", "b", "c", "d"]
    private var column: RowColumn { RowColumn().laidOut(rows, heights: [100, 100, 100, 100], screenTop: 0) }

    @Test func whatIsOnScreenStaysPutWhenRowsAboveItChangeHeight() {
        let taller = column.laidOut(rows, heights: [180, 100, 100, 100], screenTop: 250)
        #expect(taller.tops == [-80, 100, 200, 300])
        #expect(taller.height == 400)
        let shorter = column.laidOut(rows, heights: [100, 30, 100, 100], screenTop: 250)
        #expect(shorter.tops == [70, 170, 200, 300])
    }

    @Test func rowsBelowTheScreenGrowDownwards() {
        let grown = column.laidOut(rows + ["e"], heights: [100, 100, 100, 150, 60], screenTop: 250)
        #expect(grown.tops == [0, 100, 200, 300, 450])
        #expect(grown.height == 510)
    }

    @Test func whatIsOnScreenStaysPutWhenRowsComeAndGoAboveIt() {
        let unfolded = column.laidOut(["a", "a2", "a3", "b", "c", "d"], heights: [100, 40, 40, 100, 100, 100], screenTop: 250)
        #expect(unfolded.tops[4] == 200)
        let folded = unfolded.laidOut(rows, heights: [100, 100, 100, 100], screenTop: 250)
        #expect(folded.tops == [0, 100, 200, 300])
        let gone = column.laidOut(["a", "b", "d"], heights: [100, 100, 100], screenTop: 250)
        #expect(gone.tops == [0, 100, 200], "the row above it holds still when it goes itself")
    }

    @Test func theRowsOnAStretchOfTheColumnAreFound() {
        #expect(column.range(from: 150, to: 250) == 1..<3)
        #expect(column.range(from: 100, to: 200) == 1..<2, "touching an edge isn't being on screen")
        #expect(column.range(from: -500, to: 50) == 0..<1)
        #expect(column.range(from: 900, to: 950) == 4..<4)
        #expect(RowColumn().range(from: 0, to: 100).isEmpty)
    }

    @Test func theGapAtTheTopIsClosedOnce() {
        var shorter = column.laidOut(rows, heights: [100, 30, 100, 100], screenTop: 250)
        let moved = shorter.closeGap(), again = shorter.closeGap()
        #expect(moved == -70)
        #expect(shorter.tops == [0, 100, 130, 230])
        #expect(shorter.height == 330)
        #expect(again == 0)
    }

    @Test func aTranscriptCutShorterOrClearedStillLaysOut() {
        #expect(column.laidOut(["a"], heights: [100], screenTop: 350).tops == [0])
        #expect(column.laidOut(["new"], heights: [100], screenTop: 350).tops == [0])
        #expect(column.laidOut([], heights: [], screenTop: 350).height == 0)
        #expect(RowColumn().laidOut([], heights: [], screenTop: 0).height == 0)
    }
}
