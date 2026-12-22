/// Which of a transcript's newest rows are laid out whether or not they are on screen. A lazy stack
/// alone can sit at its bottom with no row built, which shows as a blank pane, above all a short one.
public enum TranscriptTail {
    static let shortest = 20, longest = 60

    /// The index the eager rows begin at, among `count` rows. It stays where it was until the tail
    /// grows long or short: a row that crosses it is built again, and forgets what was opened in it.
    public static func start(count: Int, after previous: Int?) -> Int {
        if let previous, (shortest...longest).contains(count - previous) { return previous }
        return max(count - shortest, 0)
    }
}
