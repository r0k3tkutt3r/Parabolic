import Foundation

/// An `@` mention being typed: the word the caret is in, when it starts with `@`.
public struct FileMention: Equatable, Sendable {
    /// Where the word sits in the text, `@` included, in UTF-16 units as AppKit counts them.
    public let range: NSRange
    /// What was typed after the `@`.
    public let query: String

    public static func typing(in text: String, caret: Int) -> FileMention? {
        let string = text as NSString
        guard caret > 0, caret <= string.length else { return nil }
        var start = caret
        while start > 0, !Self.isSpace(string.character(at: start - 1)) { start -= 1 }
        guard start < caret, string.character(at: start) == UInt16(UInt8(ascii: "@")) else { return nil }
        let range = NSRange(location: start, length: caret - start)
        return FileMention(range: range, query: string.substring(with: range).dropFirst().description)
    }

    /// The text with the mention swapped for the path, and where the caret goes: after it and a space.
    /// A path with spaces is quoted, as the CLIs read it.
    public func inserting(_ path: String, into text: String) -> (text: String, caret: Int) {
        let string = text as NSString
        let mention = path.contains(where: \.isWhitespace) ? "@\"\(path)\"" : "@\(path)"
        let followedBySpace = NSMaxRange(range) < string.length && Self.isSpace(string.character(at: NSMaxRange(range)))
        let replacement = followedBySpace ? mention : mention + " "
        let result = string.replacingCharacters(in: range, with: replacement)
        return (result, range.location + (mention as NSString).length + 1)
    }

    private static func isSpace(_ unit: UInt16) -> Bool {
        Character(Unicode.Scalar(unit) ?? " ").isWhitespace
    }
}
