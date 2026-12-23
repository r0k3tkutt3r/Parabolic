/// Which of the app's accents of light may show. Each one repeats something a word or a symbol
/// already says, so any of them can be missing.
public struct Highlights: Equatable, Sendable {
    /// Gradients, the selected row's fade and the New Agent button's border.
    public let accents: Bool
    /// The light around the message box and around an agent that needs the user.
    public let glows: Bool
    /// The one pass of color over a row whose turn finished out of sight.
    public let sweep: Bool

    public init(isOn: Bool, increasesContrast: Bool, reducesTransparency: Bool, reducesMotion: Bool) {
        accents = isOn
        glows = isOn && !increasesContrast && !reducesTransparency
        sweep = isOn && !reducesMotion
    }
}

extension ThemeFile {
    /// Where a gradient that starts at the accent ends: the working color, unless it looks the same
    /// as the accent or text on the accent can't be read on it. Then it is the accent moved away
    /// from that text's color, which only makes the text easier to read.
    public var accentGradientEnd: ColorPair {
        ColorPair(light: accentGradientEnd(dark: false), dark: accentGradientEnd(dark: true))
    }

    private func accentGradientEnd(dark: Bool) -> String {
        let theme = resolved
        func color(_ token: ColorToken) -> RGBA { RGBA(hex: theme.colors[token]!.hex(dark: dark))! }
        let accent = color(.accent), text = color(.onAccent), working = color(.statusWorking)
        let difference = max(abs(accent.red - working.red), abs(accent.green - working.green), abs(accent.blue - working.blue))
        if difference > 0.12, RGBA.contrast(text, on: working) >= 4.5 { return working.hex }
        let black = RGBA(red: 0, green: 0, blue: 0), white = RGBA(red: 1, green: 1, blue: 1)
        let away = RGBA.contrast(text, on: black) > RGBA.contrast(text, on: white) ? black : white
        return accent.mixed(with: away, amount: 0.35).hex
    }
}
