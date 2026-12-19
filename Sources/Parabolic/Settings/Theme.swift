import SwiftUI
import AppKit

/// Every color a view draws with. Views take colors only from here, so a theme is just these
/// tokens: a JSON file users can copy and edit.
enum ColorToken: String, CaseIterable, Codable, CodingKeyRepresentable, Identifiable {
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

    var id: Self { self }

    var label: String {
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

    enum Group: String, CaseIterable, Identifiable {
        case surfaces = "Surfaces", text = "Text", content = "Messages and cards", status = "Status", diff = "Diff", terminal = "Terminal"
        var id: Self { self }
    }

    var group: Group {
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
struct ColorPair: Codable, Hashable {
    var light: String
    var dark: String
}

/// The on-disk shape of a theme.
struct ThemeFile: Codable, Hashable {
    var name: String
    var colors: [ColorToken: ColorPair]

    init(name: String, colors: [ColorToken: ColorPair]) {
        self.name = name
        self.colors = colors
    }

    /// Unknown keys are skipped rather than failing the file, so a typo or a token from another
    /// version costs one color, not the whole theme.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let raw = try c.decode([String: ColorPair].self, forKey: .colors)
        colors = Dictionary(uniqueKeysWithValues: raw.compactMap { key, pair in
            ColorToken(rawValue: key).map { ($0, pair) }
        })
    }
}

/// A resolved theme. Each color adapts to light and dark by itself, so switching appearance
/// needs no new theme. Equality is the token values, so rows redraw only when a color changes.
struct Theme: Equatable {
    let file: ThemeFile
    private let colors: [ColorToken: Color]

    init(_ file: ThemeFile) {
        var file = file
        for token in ColorToken.allCases where file.colors[token] == nil {
            file.colors[token] = ThemeFile.parabolic.colors[token]
        }
        self.file = file
        colors = file.colors.mapValues { pair in
            let light = NSColor(hex: pair.light) ?? .textColor
            let dark = NSColor(hex: pair.dark) ?? .textColor
            return Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            })
        }
    }

    subscript(token: ColorToken) -> Color { colors[token] ?? .primary }

    static func == (lhs: Theme, rhs: Theme) -> Bool { lhs.file == rhs.file }

    static let standard = Theme(.parabolic)
}

extension EnvironmentValues {
    @Entry var theme = Theme.standard
}

extension NSColor {
    convenience init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
        let rgba = digits.count == 6 ? (value << 8) | 0xFF : value
        self.init(srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
                  blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
    }

    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        let parts = [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        let alpha = Int((c.alphaComponent * 255).rounded())
        let rgb = String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
        return alpha == 255 ? rgb : rgb + String(format: "%02X", alpha)
    }
}

extension ThemeFile {
    private static func file(_ name: String, _ pairs: [ColorToken: (String, String)]) -> ThemeFile {
        ThemeFile(name: name, colors: pairs.mapValues { ColorPair(light: $0.0, dark: $0.1) })
    }

    static let parabolic = file("Parabolic", [
        .accent: ("#0B7A70", "#2DD4BF"),
        .onAccent: ("#FFFFFF", "#0C0E12"),
        .selection: ("#DDEBEA", "#17302F"),
        .surface: ("#FBFBFC", "#111318"),
        .sidebar: ("#F2F3F5", "#0C0E12"),
        .composer: ("#FFFFFF", "#1A1D24"),
        .textPrimary: ("#14161A", "#E7E9ED"),
        .textSecondary: ("#535B68", "#9CA4B2"),
        .textTertiary: ("#69717E", "#808897"),
        .userBubble: ("#EBF0F2", "#1C2330"),
        .userBubbleText: ("#14161A", "#E7E9ED"),
        .cardFill: ("#F5F6F8", "#171A21"),
        .cardStroke: ("#E2E5EA", "#262B35"),
        .divider: ("#E6E8EC", "#20242C"),
        .codeBackground: ("#F3F4F6", "#0B0D11"),
        .inlineCode: ("#E9ECEF", "#222833"),
        .quoteBar: ("#CDD2D9", "#3A414D"),
        .approvalTint: ("#B45309", "#FBBF24"),
        .errorTint: ("#C2302E", "#F87171"),
        .statusIdle: ("#A3A9B3", "#4B5260"),
        .statusWorking: ("#0B7A70", "#2DD4BF"),
        .statusAwaiting: ("#B45309", "#FBBF24"),
        .statusFinished: ("#15803D", "#4ADE80"),
        .statusError: ("#C2302E", "#F87171"),
        .diffAdd: ("#E3F4E8", "#14301F"),
        .diffRemove: ("#FBE6E4", "#3A1A1A"),
        .terminalBlack: ("#14161A", "#262B35"),
        .terminalRed: ("#C2302E", "#F87171"),
        .terminalGreen: ("#15803D", "#4ADE80"),
        .terminalYellow: ("#B45309", "#FBBF24"),
        .terminalBlue: ("#2563C9", "#7AA7F7"),
        .terminalMagenta: ("#9333B5", "#D08CF0"),
        .terminalCyan: ("#0B7A70", "#2DD4BF"),
        .terminalWhite: ("#808897", "#D3D7DE"),
    ])

    static let paper = file("Paper", [
        .accent: ("#B9583A", "#E08A69"),
        .onAccent: ("#FFFFFF", "#1E1D1B"),
        .selection: ("#F0DDD3", "#43332B"),
        .surface: ("#FAF8F3", "#262523"),
        .sidebar: ("#F0EDE4", "#1E1D1B"),
        .composer: ("#FFFEFB", "#302F2C"),
        .textPrimary: ("#2A2925", "#ECE9E1"),
        .textSecondary: ("#69665E", "#ABA79D"),
        .textTertiary: ("#736F66", "#97938A"),
        .userBubble: ("#EFEBE1", "#35332F"),
        .userBubbleText: ("#2A2925", "#ECE9E1"),
        .cardFill: ("#F4F1E9", "#2D2C29"),
        .cardStroke: ("#E3DFD3", "#3B3935"),
        .divider: ("#E6E2D7", "#393733"),
        .codeBackground: ("#F2EEE5", "#1E1D1B"),
        .inlineCode: ("#EAE5D9", "#3A3834"),
        .quoteBar: ("#D5CFC0", "#55524B"),
        .approvalTint: ("#B86A12", "#F0A85A"),
        .errorTint: ("#B33A2E", "#F07A6C"),
        .statusIdle: ("#ABA69A", "#625F58"),
        .statusWorking: ("#B9583A", "#E08A69"),
        .statusAwaiting: ("#B86A12", "#F0A85A"),
        .statusFinished: ("#4C8A4F", "#7FC17F"),
        .statusError: ("#B33A2E", "#F07A6C"),
        .diffAdd: ("#E6F0DC", "#27331F"),
        .diffRemove: ("#F6E1DA", "#3D2621"),
        .terminalBlack: ("#2A2925", "#3B3935"),
        .terminalRed: ("#B33A2E", "#F07A6C"),
        .terminalGreen: ("#4C8A4F", "#7FC17F"),
        .terminalYellow: ("#B86A12", "#F0A85A"),
        .terminalBlue: ("#3E6FA8", "#8AB0DB"),
        .terminalMagenta: ("#94508F", "#CF98C6"),
        .terminalCyan: ("#2F7F78", "#7DC4BA"),
        .terminalWhite: ("#8A867B", "#D8D4CA"),
    ])

    static let builtIn = [parabolic, paper]
    /// Bump when a built-in palette changes, so the seeded files are rewritten once.
    static let builtInVersion = 3
}
