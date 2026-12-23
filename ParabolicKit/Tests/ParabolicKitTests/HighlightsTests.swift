import Testing
@testable import ParabolicKit

@Suite struct HighlightsTests {
    private func highlights(isOn: Bool = true, contrast: Bool = false, transparency: Bool = false,
                            motion: Bool = false) -> Highlights {
        Highlights(isOn: isOn, increasesContrast: contrast, reducesTransparency: transparency, reducesMotion: motion)
    }

    @Test func offLeavesNothing() {
        let off = highlights(isOn: false)
        #expect(!off.accents && !off.glows && !off.sweep)
    }

    @Test func eachAccessibilitySettingRemovesOnlyItsOwnEffects() {
        let all = highlights()
        #expect(all.accents && all.glows && all.sweep)
        for still in [highlights(contrast: true), highlights(transparency: true)] {
            #expect(still.accents && !still.glows && still.sweep)
        }
        let reduced = highlights(motion: true)
        #expect(reduced.accents && reduced.glows && !reduced.sweep)
    }

    @Test(arguments: ThemeFile.builtIn, [false, true])
    func textOnTheAccentReadsAlongTheWholeGradientAndItsEndsDiffer(_ theme: ThemeFile, dark: Bool) throws {
        let start = try #require(theme.colors[.accent].flatMap { RGBA(hex: $0.hex(dark: dark)) })
        let text = try #require(theme.colors[.onAccent].flatMap { RGBA(hex: $0.hex(dark: dark)) })
        let end = try #require(RGBA(hex: theme.accentGradientEnd.hex(dark: dark)))
        for step in stride(from: 0, through: 1, by: 0.1) {
            let ratio = RGBA.contrast(text, on: start.mixed(with: end, amount: step))
            #expect(ratio >= 4.5, "\(theme.name) \(dark ? "dark" : "light") at \(step): \(ratio)")
        }
        // By channel, since two hues can be equally bright.
        let difference = max(abs(start.red - end.red), abs(start.green - end.green), abs(start.blue - end.blue))
        #expect(difference > 0.1, "\(theme.name) \(dark ? "dark" : "light")")
    }

    @Test func theGradientEndsAtTheWorkingColorWhenThatIsAColorOfItsOwn() {
        #expect(ThemeFile.orbit.accentGradientEnd == ThemeFile.orbit.colors[.statusWorking])
    }

    @Test func aWorkingColorThatHidesTheTextIsNotUsed() throws {
        var theme = ThemeFile.orbit
        theme.colors[.statusWorking] = ColorPair(light: "#FFE066", dark: "#1A1030")
        for dark in [false, true] {
            let text = try #require(RGBA(hex: ThemeFile.orbit.colors[.onAccent]!.hex(dark: dark)))
            let end = try #require(RGBA(hex: theme.accentGradientEnd.hex(dark: dark)))
            #expect(RGBA.contrast(text, on: end) >= 4.5)
        }
    }
}
