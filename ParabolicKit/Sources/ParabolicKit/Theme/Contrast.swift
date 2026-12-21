import Foundation

/// An sRGB color with alpha, each component 0...1.
public struct RGBA: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// `#RRGGBB` or `#RRGGBBAA`, with or without the `#`.
    public init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
        let rgba = digits.count == 6 ? (value << 8) | 0xFF : value
        self.init(red: Double((rgba >> 24) & 0xFF) / 255, green: Double((rgba >> 16) & 0xFF) / 255,
                  blue: Double((rgba >> 8) & 0xFF) / 255, alpha: Double(rgba & 0xFF) / 255)
    }

    public var hex: String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        let rgb = String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        return alpha >= 1 ? rgb : rgb + String(format: "%02X", byte(alpha))
    }

    /// This color painted over an opaque one.
    public func over(_ background: RGBA) -> RGBA {
        guard alpha < 1 else { return self }
        return RGBA(red: red * alpha + background.red * (1 - alpha),
                    green: green * alpha + background.green * (1 - alpha),
                    blue: blue * alpha + background.blue * (1 - alpha))
    }

    public func mixed(with other: RGBA, amount: Double) -> RGBA {
        RGBA(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
             blue: blue + (other.blue - blue) * amount)
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, 1 to 21. A translucent foreground is judged as painted over the background.
    public static func contrast(_ foreground: RGBA, on background: RGBA) -> Double {
        let a = foreground.over(background).luminance, b = background.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// A foreground token that has to stay readable on a background token.
public struct ContrastPair: Hashable, Sendable {
    public let foreground: ColorToken
    public let background: ColorToken
    /// 4.5 for text. 3 for marks that carry meaning without words, like the idle dot.
    public let minimum: Double

    init(_ foreground: ColorToken, _ background: ColorToken, _ minimum: Double = 4.5) {
        self.foreground = foreground
        self.background = background
        self.minimum = minimum
    }
}

public struct ContrastFailure: Hashable, Sendable {
    public let pair: ContrastPair
    public let isDark: Bool
    public let ratio: Double

    /// A short warning to show beside `token`, which is one side of the pair.
    public func message(for token: ColorToken) -> String {
        let mode = isDark ? "dark" : "light"
        let ratio = String(format: "%.1f", (self.ratio * 10).rounded(.down) / 10)
        let detail = "\(ratio):1 in \(mode) mode, needs \(pair.minimum == 3 ? "3" : "4.5")"
        return token == pair.foreground
            ? "Hard to see on \(pair.background.plainLabel) (\(detail))"
            : "\(pair.foreground.plainLabel) is hard to see on this (\(detail))"
    }
}

extension ColorToken {
    /// The label without a parenthetical, for use inside a sentence.
    public var plainLabel: String { label.components(separatedBy: " (")[0] }
}

/// The pairs every theme should keep readable: text on the surfaces it sits on, accent on the
/// surfaces it labels, status colors on the sidebar and diff rows, and the idle dot.
public enum ThemeContrast {
    public static let pairs: [ContrastPair] = [
        ContrastPair(.textPrimary, .surface), ContrastPair(.textSecondary, .surface),
        ContrastPair(.textTertiary, .surface), ContrastPair(.textTertiary, .cardFill),
        ContrastPair(.textTertiary, .sidebar), ContrastPair(.textTertiary, .composer),
        ContrastPair(.textTertiary, .codeBackground), ContrastPair(.textTertiary, .diffAdd),
        ContrastPair(.textTertiary, .diffRemove), ContrastPair(.textSecondary, .sidebar),
        ContrastPair(.textSecondary, .cardFill), ContrastPair(.textPrimary, .selection),
        ContrastPair(.userBubbleText, .userBubble),
        ContrastPair(.accent, .surface), ContrastPair(.accent, .composer), ContrastPair(.accent, .sidebar),
        ContrastPair(.accent, .selection), ContrastPair(.onAccent, .accent),
        ContrastPair(.statusWorking, .sidebar), ContrastPair(.statusAwaiting, .sidebar),
        ContrastPair(.statusError, .sidebar), ContrastPair(.statusFinished, .surface),
        ContrastPair(.statusFinished, .diffAdd), ContrastPair(.statusError, .diffRemove),
        ContrastPair(.approvalTint, .surface), ContrastPair(.errorTint, .surface),
        ContrastPair(.statusIdle, .surface, 3), ContrastPair(.statusIdle, .sidebar, 3),
        ContrastPair(.statusIdle, .cardFill, 3),
    ]

    /// nil when either color is missing or doesn't parse.
    public static func ratio(of pair: ContrastPair, in theme: ThemeFile, dark: Bool) -> Double? {
        guard let fg = theme.colors[pair.foreground].flatMap({ RGBA(hex: $0.hex(dark: dark)) }),
              let bg = theme.colors[pair.background].flatMap({ RGBA(hex: $0.hex(dark: dark)) }) else { return nil }
        // A translucent background is judged over the transcript, which is what sits behind it.
        let base = theme.colors[.surface].flatMap { RGBA(hex: $0.hex(dark: dark)) } ?? bg
        return RGBA.contrast(fg, on: bg.over(base))
    }

    /// Every pair below its minimum, in either appearance, for a theme with its gaps filled in.
    public static func failures(in theme: ThemeFile) -> [ContrastFailure] {
        let theme = theme.resolved
        return pairs.flatMap { pair in
            [false, true].compactMap { dark -> ContrastFailure? in
                guard let ratio = ratio(of: pair, in: theme, dark: dark), ratio < pair.minimum else { return nil }
                return ContrastFailure(pair: pair, isDark: dark, ratio: ratio)
            }
        }
    }

    public static func failures(involving token: ColorToken, in theme: ThemeFile) -> [ContrastFailure] {
        failures(in: theme).filter { $0.pair.foreground == token || $0.pair.background == token }
    }
}
