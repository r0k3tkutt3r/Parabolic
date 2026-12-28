import CoreGraphics

/// Whether a transcript stays at its end as it grows. The reader scrolling up stops it at once, not when
/// the scroll is over, so a reply still streaming can't pull them back. Growth alone never does.
public struct EndFollowing: Equatable, Sendable {
    public struct Reach: Equatable, Sendable {
        public var offset: CGFloat
        public var content: CGFloat
        public var container: CGFloat

        public init(offset: CGFloat, content: CGFloat, container: CGFloat) {
            self.offset = offset
            self.content = content
            self.container = container
        }

        fileprivate var end: CGFloat { max(content - container, 0) }
        public var isNearEnd: Bool { offset >= end - 80 }
    }

    public private(set) var isOn = true
    /// The last place that was the end, or was taken for it. Scrolling past the end springs back to where
    /// the end was, though a reply may have grown since.
    private var rest = CGFloat.infinity

    public init() {}

    public mutating func set(_ on: Bool) { isOn = on }

    /// What's on screen moved, or the transcript changed. The app itself only ever scrolls down to the end,
    /// or along with rows that got shorter, so going up otherwise is the reader.
    public mutating func scrolled(from old: Reach, to new: Reach) {
        if new.offset >= new.end - 1 {
            isOn = true
            rest = new.end
        } else if new.content < old.content || new.container != old.container {
            rest = min(rest, new.end)
        } else if new.offset < old.offset, new.offset < rest - 1 {
            isOn = false
        }
    }

    /// The reader's scroll is over. Coming to rest near the end is as good as reaching it.
    public mutating func settled(at reach: Reach) {
        guard reach.isNearEnd else { return }
        isOn = true
        rest = min(reach.offset, reach.end)
    }
}
