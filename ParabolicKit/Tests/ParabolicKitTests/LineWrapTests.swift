import CoreGraphics
import Testing
@testable import ParabolicKit

@Suite struct LineWrapTests {
    /// The failure card's "Copy details" and "Edit and resend".
    private let buttons: [CGFloat] = [99, 119]

    @Test func itemsShareALineWhileTheyFit() {
        #expect(LineWrap.lines(buttons, spacing: 8, in: 226) == [0..<2])
        #expect(LineWrap.lines(buttons, spacing: 8, in: 225) == [0..<1, 1..<2], "the gap counts")
    }

    @Test func theFailureCardsButtonsStackInTheNarrowestPane() {
        // 220 less the column's and the card's padding.
        #expect(LineWrap.lines(buttons, spacing: 8, in: 220 - 24 - 20) == [0..<1, 1..<2])
    }

    @Test func anItemWiderThanTheRoomHasALineToItself() {
        #expect(LineWrap.lines([40, 300, 40, 40], spacing: 8, in: 100) == [0..<1, 1..<2, 2..<4])
        #expect(LineWrap.lines([300], spacing: 8, in: 100) == [0..<1])
        #expect(LineWrap.lines([], spacing: 8, in: 100) == [])
    }
}
