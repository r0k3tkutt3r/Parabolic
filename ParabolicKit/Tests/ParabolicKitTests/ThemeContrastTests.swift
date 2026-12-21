import Testing
@testable import ParabolicKit

@Suite struct ThemeContrastTests {
    @Test func everyBuiltInPairMeetsItsMinimumInBothAppearances() {
        for theme in ThemeFile.builtIn {
            let failures = ThemeContrast.failures(in: theme)
            #expect(failures.isEmpty, "\(theme.name): \(failures.map { "\($0.pair.foreground)/\($0.pair.background) \($0.isDark ? "dark" : "light") \($0.ratio)" })")
        }
    }

    @Test func theAuditMatrixIsCovered() {
        let audited: [(ColorToken, ColorToken)] = [
            (.textPrimary, .surface), (.textSecondary, .surface), (.textTertiary, .surface), (.textTertiary, .cardFill),
            (.textTertiary, .sidebar), (.textTertiary, .composer), (.textTertiary, .codeBackground),
            (.textTertiary, .diffAdd), (.textTertiary, .diffRemove), (.accent, .surface), (.accent, .composer),
            (.statusWorking, .sidebar), (.statusAwaiting, .sidebar), (.statusError, .sidebar), (.statusIdle, .surface),
            (.statusFinished, .diffAdd), (.statusError, .diffRemove), (.statusFinished, .surface),
            (.userBubbleText, .userBubble),
        ]
        for (fg, bg) in audited {
            #expect(ThemeContrast.pairs.contains { $0.foreground == fg && $0.background == bg }, "\(fg) on \(bg)")
        }
        #expect(ThemeContrast.pairs.first { $0.foreground == .statusIdle && $0.background == .surface }?.minimum == 3)
    }

    @Test func builtInsHaveEveryTokenInBothAppearances() {
        for theme in ThemeFile.builtIn {
            for token in ColorToken.allCases {
                let pair = theme.colors[token]
                #expect(pair.flatMap { RGBA(hex: $0.light) } != nil && pair.flatMap { RGBA(hex: $0.dark) } != nil,
                        "\(theme.name) \(token)")
            }
        }
    }

    @Test func contrastMatchesTheWCAGDefinition() throws {
        let white = try #require(RGBA(hex: "#FFFFFF")), black = try #require(RGBA(hex: "#000000"))
        #expect(abs(RGBA.contrast(white, on: black) - 21) < 0.001)
        #expect(abs(RGBA.contrast(white, on: white) - 1) < 0.001)
        // The audit's own figure for Parabolic's primary ink on its dark surface.
        let ink = try #require(RGBA(hex: "#E7E9ED")), surface = try #require(RGBA(hex: "#111318"))
        #expect(abs(RGBA.contrast(ink, on: surface) - 15.29) < 0.01)
    }

    @Test func aLowContrastEditIsReportedWithBothSidesNamed() {
        var theme = ThemeFile.parabolic
        theme.colors[.textTertiary] = ColorPair(light: "#C0C0C0", dark: "#808897")
        let failures = ThemeContrast.failures(involving: .textTertiary, in: theme)
        #expect(failures.contains { $0.pair.background == .surface && !$0.isDark })
        let message = failures.first { $0.pair.background == .surface }?.message(for: .textTertiary)
        #expect(message?.contains("Transcript background") == true)
        #expect(message?.contains("light") == true)
        #expect(ThemeContrast.failures(involving: .statusError, in: theme).isEmpty)
    }

    @Test func aThemeWithoutOnAccentAndSelectionGetsValuesFromItsOwnColors() throws {
        var old = ThemeFile.parabolic.removing([.onAccent, .selection])
        old.colors[.accent] = ColorPair(light: "#FFE066", dark: "#102030")
        let derived = old.resolved
        // Ink that reads on the accent: dark on a light accent, white on a dark one.
        let onLight = try #require(derived.colors[.onAccent].flatMap { RGBA(hex: $0.light) })
        let onDark = try #require(derived.colors[.onAccent].flatMap { RGBA(hex: $0.dark) })
        #expect(onLight.luminance < 0.1)
        #expect(onDark.luminance > 0.9)
        #expect(derived.colors[.selection] != nil)
        #expect(derived.colors[.selection] != ThemeFile.parabolic.colors[.selection])
    }

    @Test func aThemeFromBeforeTheTerminalGetsParabolicsTerminalColors() {
        let old = ThemeFile.paper.removing([.terminalRed, .terminalWhite])
        #expect(old.resolved.colors[.terminalRed] == ThemeFile.parabolic.colors[.terminalRed])
        #expect(old.resolved.colors[.terminalWhite] == ThemeFile.parabolic.colors[.terminalWhite])
    }

    @Test func derivedColorsKeepTheirThemesReadable() {
        for theme in ThemeFile.builtIn {
            let stripped = theme.removing([.onAccent, .selection])
            let failures = ThemeContrast.failures(in: stripped).filter {
                $0.pair.foreground == .onAccent || $0.pair.background == .selection || $0.pair.foreground == .textPrimary
            }
            #expect(failures.isEmpty, "\(theme.name): \(failures)")
        }
    }

    @Test func anUnparseableColorFallsBackToParabolicsAndIsReported() {
        var theme = ThemeFile.paper
        theme.colors[.accent] = ColorPair(light: "teal", dark: "#E08A69")
        #expect(theme.invalidColors.map(\.token) == [.accent])
        #expect(theme.resolved.colors[.accent] == ThemeFile.parabolic.colors[.accent])
    }
}
