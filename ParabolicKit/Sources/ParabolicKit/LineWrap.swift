import CoreGraphics

/// Breaks a row of items into lines, as text breaks into words.
public enum LineWrap {
    /// The items on each line, given their full widths. One wider than the room has a line to itself.
    public static func lines(_ widths: [CGFloat], spacing: CGFloat, in room: CGFloat) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        var used: CGFloat = 0
        for (index, width) in widths.enumerated() {
            if index > start, used + spacing + width > room {
                lines.append(start..<index)
                start = index
                used = width
            } else {
                used += (index > start ? spacing : 0) + width
            }
        }
        if !widths.isEmpty { lines.append(start..<widths.count) }
        return lines
    }
}
