import SwiftUI
import ParabolicKit

/// Puts the current theme, fonts and motion into the environment of a scene, so every view in it
/// redraws the moment a setting changes.
private struct StyledEnvironment: ViewModifier {
    @Environment(AppSettings.self) private var settings
    @Environment(ThemeLibrary.self) private var library
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion

    func body(content: Content) -> some View {
        let theme = library.theme(named: settings.themeName)
        content
            .environment(\.theme, theme)
            .environment(\.typography, settings.typography)
            .environment(\.chrome, ChromeFonts(size: settings.interfaceSize))
            .environment(\.motion, Motion(reduced: reducesMotion))
            .environment(\.glass, theme.isMatrix ? .solid : settings.glass)
            .environment(\.sendKey, settings.sendKey)
            .controlSize(controlSize)
            .tint(theme[.accent])
    }

    private var reducesMotion: Bool {
        switch settings.motion {
        case .system: systemReducesMotion
        case .reduced: true
        case .full: false
        }
    }

    private var controlSize: ControlSize {
        switch settings.interfaceSize {
        case .small: .small
        case .medium: .regular
        case .large: .large
        }
    }
}

extension View {
    func styledEnvironment() -> some View { modifier(StyledEnvironment()) }
}
