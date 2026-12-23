import CoreGraphics
import Testing
@testable import ParabolicKit

@Suite struct HeaderFitTests {
    /// "Error: Interrupted: Parabolic quit during this turn." with a start chip and a chain chip, as measured.
    private let long: [HeaderFit: CGFloat] = [.whole: 527, .chainSymbols: 362, .symbols: 78]

    @Test func chipNamesGoThenTheLabelIsCutThenItGoes() {
        #expect(HeaderFit.most(in: 527, widths: long) == .whole)
        #expect(HeaderFit.most(in: 526, widths: long) == .chainSymbols, "names go before the label is touched")
        #expect(HeaderFit.most(in: 361, widths: long) == .chainSymbols, "then the label is cut")
        #expect(HeaderFit.most(in: 138, widths: long) == .chainSymbols)
        #expect(HeaderFit.most(in: 137, widths: long) == .symbols, "too little of it left to read")
        #expect(HeaderFit.most(in: 0, widths: long) == .symbols)
    }

    @Test func aShortLabelStaysWhileItFitsWhole() {
        // "Ready", narrower than the least a cut label keeps.
        let short: [HeaderFit: CGFloat] = [.whole: 160, .chainSymbols: 118, .symbols: 78]
        #expect(HeaderFit.most(in: 118, widths: short) == .chainSymbols)
        #expect(HeaderFit.most(in: 117, widths: short) == .symbols)
    }

    @Test func everythingReturnsOnceTheLabelIsShortAgain() {
        #expect(HeaderFit.most(in: 300, widths: long) == .chainSymbols)
        #expect(HeaderFit.most(in: 300, widths: [.whole: 298, .chainSymbols: 140, .symbols: 78]) == .whole)
        #expect(HeaderFit.most(in: 300, widths: [:]) == .whole, "nothing measured yet")
    }

    @Test func theToolbarKeepsRoomForTheTitle() {
        // The reported window: 1000 wide with a 292 sidebar. The toolbar dropped a 534 item there.
        let room = HeaderFit.toolbarRoom(detailWidth: 1000 - 292, hidesSidebar: false)
        #expect(room < 534 && room <= 708 - 172)
        #expect(HeaderFit.toolbarRoom(detailWidth: 1000, hidesSidebar: true) <= 1000 - 172 - 132,
                "without the sidebar, the window's buttons stand before the title")
        #expect(HeaderFit.toolbarRoom(detailWidth: 100, hidesSidebar: false) == 0, "never negative")
    }

    @Test func theSidebarLeavesRoomForTheSymbolsInTheSmallestWindow() {
        // Dragged to 600 in an 820 window, it left the toolbar no room even for the side panel button.
        let sidebar = HeaderFit.maxSidebarWidth(windowWidth: 820)
        // Measured: the side panel button is 36, and the symbols with four chips 224 at the largest interface size.
        #expect(HeaderFit.toolbarRoom(detailWidth: 820 - sidebar, hidesSidebar: false) >= 36 + 224)
        #expect(sidebar >= 300, "still wide enough to use")
        #expect(HeaderFit.maxSidebarWidth(windowWidth: 1600) >= 600, "a wide window doesn't hold it back")
        #expect(HeaderFit.maxSidebarWidth(windowWidth: 500) == 220)
        #expect(HeaderFit.maxSidebarWidth(windowWidth: 0) == .infinity, "a window not measured yet doesn't squeeze it")
    }
}
