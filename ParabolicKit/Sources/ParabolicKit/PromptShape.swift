import Foundation

/// How much of the column a message of the user's may take.
public enum PromptShape {
    /// A short prompt is read like speech and stays narrow; code and pasted text keep their lines.
    public static let proseFraction = 0.75

    public static func widthFraction(of text: String) -> Double { isWide(text) ? 1 : proseFraction }

    /// A fenced block, a paste of several lines, or a token no wrapping can break nicely.
    static func isWide(_ text: String) -> Bool {
        if text.contains("```") { return true }
        if text.split(separator: "\n", omittingEmptySubsequences: false).count >= 6 { return true }
        return text.split(whereSeparator: \.isWhitespace).contains { $0.count > 40 }
    }
}
