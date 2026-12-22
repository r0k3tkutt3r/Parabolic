import SwiftUI
import AppKit
import ParabolicKit

/// A resolved theme. Each color adapts to light and dark by itself, so switching appearance
/// needs no new theme. Equality is the token values, so rows redraw only when a color changes.
struct Theme: Equatable {
    let file: ThemeFile
    private let colors: [ColorToken: Color]

    init(_ file: ThemeFile) {
        let file = file.resolved
        self.file = file
        colors = file.colors.mapValues { pair in
            let light = NSColor(hex: pair.light) ?? .textColor
            let dark = NSColor(hex: pair.dark) ?? .textColor
            // SwiftUI also resolves colors on its render thread, where a main-actor closure traps.
            return Color(nsColor: NSColor(name: nil) { @Sendable appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            })
        }
    }

    subscript(token: ColorToken) -> Color { colors[token] ?? .primary }

    var isMatrix: Bool { file.name == ThemeFile.matrix.name }

    static func == (lhs: Theme, rhs: Theme) -> Bool { lhs.file == rhs.file }

    static let standard = Theme(.parabolic)
}

extension EnvironmentValues {
    @Entry var theme = Theme.standard
}

extension ThemeLibrary {
    func theme(named name: String) -> Theme { Theme(file(named: name)) }
}

extension NSColor {
    convenience init?(hex: String) {
        guard let color = RGBA(hex: hex) else { return nil }
        self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }

    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return RGBA(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent).hex
    }
}
