import Foundation

/// Every color a view draws with. Views take colors only from here, so a theme is just these
/// tokens: a JSON file users can copy and edit.
public enum ColorToken: String, CaseIterable, Codable, CodingKeyRepresentable, Identifiable, Sendable {
    case accent, onAccent, selection
    case surface, sidebar, composer
    case textPrimary, textSecondary, textTertiary
    case userBubble, userBubbleText
    case cardFill, cardStroke, divider
    case codeBackground, inlineCode, quoteBar
    case approvalTint, errorTint
    case statusIdle, statusWorking, statusAwaiting, statusFinished, statusError
    case diffAdd, diffRemove
    case terminalBlack, terminalRed, terminalGreen, terminalYellow
    case terminalBlue, terminalMagenta, terminalCyan, terminalWhite

    public var id: Self { self }

    public var label: String {
        switch self {
        case .accent: "Accent"
        case .onAccent: "Text on accent"
        case .selection: "Selection"
        case .surface: "Transcript background"
        case .sidebar: "Sidebar (solid)"
        case .composer: "Message box (solid)"
        case .textPrimary: "Text"
        case .textSecondary: "Secondary text"
        case .textTertiary: "Tertiary text"
        case .userBubble: "Your messages"
        case .userBubbleText: "Your message text"
        case .cardFill: "Card fill"
        case .cardStroke: "Card border"
        case .divider: "Dividers"
        case .codeBackground: "Code block"
        case .inlineCode: "Inline code"
        case .quoteBar: "Quote bar"
        case .approvalTint: "Approval"
        case .errorTint: "Error"
        case .statusIdle: "Idle"
        case .statusWorking: "Working"
        case .statusAwaiting: "Awaiting approval"
        case .statusFinished: "Finished"
        case .statusError: "Failed"
        case .diffAdd: "Diff added"
        case .diffRemove: "Diff removed"
        case .terminalBlack: "Black"
        case .terminalRed: "Red"
        case .terminalGreen: "Green"
        case .terminalYellow: "Yellow"
        case .terminalBlue: "Blue"
        case .terminalMagenta: "Magenta"
        case .terminalCyan: "Cyan"
        case .terminalWhite: "White"
        }
    }

    public enum Group: String, CaseIterable, Identifiable, Sendable {
        case surfaces = "Surfaces", text = "Text", content = "Messages and cards", status = "Status", diff = "Diff", terminal = "Terminal"
        public var id: Self { self }
    }

    public var group: Group {
        switch self {
        case .accent, .onAccent, .selection, .surface, .sidebar, .composer, .divider: .surfaces
        case .textPrimary, .textSecondary, .textTertiary: .text
        case .userBubble, .userBubbleText, .cardFill, .cardStroke, .codeBackground, .inlineCode, .quoteBar,
             .approvalTint, .errorTint: .content
        case .statusIdle, .statusWorking, .statusAwaiting, .statusFinished, .statusError: .status
        case .diffAdd, .diffRemove: .diff
        case .terminalBlack, .terminalRed, .terminalGreen, .terminalYellow,
             .terminalBlue, .terminalMagenta, .terminalCyan, .terminalWhite: .terminal
        }
    }
}

/// One token's color in each appearance, as `#RRGGBB` or `#RRGGBBAA`.
public struct ColorPair: Codable, Hashable, Sendable {
    public var light: String
    public var dark: String

    public init(light: String, dark: String) {
        self.light = light
        self.dark = dark
    }

    public func hex(dark isDark: Bool) -> String { isDark ? dark : light }
}

/// The on-disk shape of a theme.
public struct ThemeFile: Codable, Hashable, Sendable {
    public var name: String
    public var colors: [ColorToken: ColorPair]

    public init(name: String, colors: [ColorToken: ColorPair]) {
        self.name = name
        self.colors = colors
    }

    /// Unknown keys are skipped rather than failing the file, so a typo or a token from another
    /// version costs one color, not the whole theme.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let raw = try c.decode([String: ColorPair].self, forKey: .colors)
        colors = Dictionary(uniqueKeysWithValues: raw.compactMap { key, pair in
            ColorToken(rawValue: key).map { ($0, pair) }
        })
    }

    func removing(_ tokens: Set<ColorToken>) -> ThemeFile {
        ThemeFile(name: name, colors: colors.filter { !tokens.contains($0.key) })
    }

    /// The tokens whose colors don't parse. Such a theme still loads; those colors fall back.
    public var invalidColors: [(token: ColorToken, hex: String)] {
        ColorToken.allCases.flatMap { token in
            guard let pair = colors[token] else { return [(ColorToken, String)]() }
            return [pair.light, pair.dark].filter { RGBA(hex: $0) == nil }.map { (token, $0) }
        }
    }

    /// Every token filled in. A file written before `onAccent` and `selection` existed gets values
    /// derived from its own accent and sidebar, not borrowed from another theme. Any other missing
    /// or unparseable color comes from Parabolic.
    public var resolved: ThemeFile {
        var file = self
        for token in ColorToken.allCases {
            let usable = file.colors[token].flatMap { RGBA(hex: $0.light) != nil && RGBA(hex: $0.dark) != nil ? $0 : nil }
            guard usable == nil else { continue }
            file.colors[token] = Self.derived(token, from: file) ?? ThemeFile.parabolic.colors[token]
        }
        return file
    }

    /// Whether the theme is dark, when it is the same in both appearances; nil when it has a look for each.
    public var onlyAppearanceIsDark: Bool? {
        guard let pair = resolved.colors[.surface], let light = RGBA(hex: pair.light), let dark = RGBA(hex: pair.dark) else { return nil }
        // Below this, white text reads better than black.
        let isDark = [light, dark].map { $0.luminance < 0.179 }
        return isDark[0] == isDark[1] ? isDark[0] : nil
    }

    private static func derived(_ token: ColorToken, from file: ThemeFile) -> ColorPair? {
        func side(dark: Bool) -> String? {
            guard let accent = file.colors[.accent].flatMap({ RGBA(hex: $0.hex(dark: dark)) }) else { return nil }
            switch token {
            case .onAccent:
                let ink = RGBA(hex: "#111111")!, white = RGBA(hex: "#FFFFFF")!
                return (RGBA.contrast(ink, on: accent) >= RGBA.contrast(white, on: accent) ? ink : white).hex
            case .selection:
                guard let sidebar = file.colors[.sidebar].flatMap({ RGBA(hex: $0.hex(dark: dark)) }) else { return nil }
                return sidebar.mixed(with: accent, amount: dark ? 0.17 : 0.07).hex
            default:
                return nil
            }
        }
        guard let light = side(dark: false), let dark = side(dark: true) else { return nil }
        return ColorPair(light: light, dark: dark)
    }
}
