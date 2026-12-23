import CoreGraphics

/// How much a lone pane's status and chain chips say in the toolbar, from the most to the least.
public enum HeaderFit: CaseIterable, Sendable {
    case whole
    /// Chips are only their symbols. The status label is cut short if it has to be.
    case chainSymbols
    /// The status is only its symbol too.
    case symbols

    /// The least width a status label is still worth reading at.
    static let minLabelWidth: CGFloat = 60
    /// What the window's title and the gaps around it take. The toolbar drops an item that would leave
    /// less than 172, and an item it has dropped no longer updates, so it wouldn't come back by itself.
    static let titleRoom: CGFloat = 180
    /// How far the window buttons and the sidebar button push the title when the sidebar is hidden.
    static let windowControlsRoom: CGFloat = 140

    /// The least width beside the sidebar that still has room for the symbols, four chips among them.
    static let minDetailWidth: CGFloat = 440
    public static let minSidebarWidth: CGFloat = 220

    /// The widest the sidebar may be in a window this wide; 0 is one not measured yet.
    public static func maxSidebarWidth(windowWidth: CGFloat) -> CGFloat {
        windowWidth == 0 ? .infinity : max(minSidebarWidth, windowWidth - minDetailWidth)
    }

    /// The most that says fits in `room`, given each one's full width; one not yet measured fits.
    public static func most(in room: CGFloat, widths: [HeaderFit: CGFloat]) -> HeaderFit {
        if widths[.whole, default: 0] <= room { return .whole }
        let leastCut = min(widths[.symbols, default: 0] + minLabelWidth, widths[.chainSymbols, default: 0])
        return leastCut <= room ? .chainSymbols : .symbols
    }

    /// The toolbar's width for items after the title. `detailWidth` is all that's beside the sidebar.
    public static func toolbarRoom(detailWidth: CGFloat, hidesSidebar: Bool) -> CGFloat {
        max(0, detailWidth - titleRoom - (hidesSidebar ? windowControlsRoom : 0))
    }
}
