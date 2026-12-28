import CoreGraphics

/// Where the opening page puts its glass and its projects in a pane of any size.
public struct OpeningLayout: Equatable, Sendable {
    /// The glass, by its focus and the points in one focal length.
    public struct Glass: Equatable, Sendable {
        public let focus: CGPoint
        public let scale: CGFloat
        /// Points across one character when the glass is drawn in code, small enough to keep the ball's shape.
        public var letterWidth: CGFloat { min(max(scale / 23, 5), 8) }
    }

    /// The projects stand beside the glass; in a narrow pane they sit under it.
    public let isWide: Bool
    /// Smaller type and closer rows.
    public let isCompact: Bool
    /// nil in a pane with room for the projects alone.
    public let glass: Glass?
    public let leading: CGFloat
    /// As far as the end of the short arm, so no name runs onto the glass.
    public let listWidth: CGFloat
    /// The projects stay below this, clear of glass that hangs over them.
    public let listTop: CGFloat
    /// Where the list starts to scroll.
    public let maxListHeight: CGFloat

    public init(size: CGSize) {
        let width = size.width, height = size.height
        isWide = width >= 560
        isCompact = height < 600 || !isWide
        if isWide {
            let glass = Glass(focus: CGPoint(x: width * (width < 900 ? 0.74 : 0.69), y: height * 0.44),
                              scale: min(width * 0.138, height * 0.186))
            leading = max(28, width * 0.06)
            listWidth = glass.focus.x - glass.scale * 2.46 - leading
            listTop = 0
            maxListHeight = height * 0.5
            self.glass = glass
        } else {
            let glass = height < 560 ? nil : Glass(focus: CGPoint(x: width * 0.60, y: height * 0.235),
                                                   scale: min(width * 0.17, height * 0.11))
            leading = 24
            listWidth = width - leading - 20
            // The bowl's outer face is 1.7 focal lengths below the focus.
            listTop = glass.map { $0.focus.y + $0.scale * 1.75 } ?? 0
            // The message box, Choose Folder and their margins take the rest.
            maxListHeight = glass == nil ? height : max(80, height - listTop - 190)
            self.glass = glass
        }
    }
}
