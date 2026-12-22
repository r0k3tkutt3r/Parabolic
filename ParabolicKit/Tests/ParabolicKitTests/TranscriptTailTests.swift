import Testing
@testable import ParabolicKit

@Suite struct TranscriptTailTests {
    @Test func theNewestRowsAreAlwaysInTheTail() {
        #expect(TranscriptTail.start(count: 0, after: nil) == 0)
        #expect(TranscriptTail.start(count: 7, after: nil) == 0)
        #expect(TranscriptTail.start(count: 500, after: nil) == 480)
    }

    @Test func theBoundaryHoldsWhileRowsArriveThenCatchesUp() {
        var start = TranscriptTail.start(count: 100, after: nil)
        for count in 101...140 { start = TranscriptTail.start(count: count, after: start) }
        #expect(start == 80, "no row has crossed it")
        #expect(TranscriptTail.start(count: 141, after: start) == 121)
    }

    @Test func rowsFoldingOrBeingClearedAwayMoveItBack() {
        #expect(TranscriptTail.start(count: 90, after: 80) == 70)
        #expect(TranscriptTail.start(count: 3, after: 80) == 0)
    }
}
