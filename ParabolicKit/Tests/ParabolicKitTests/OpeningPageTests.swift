import CoreGraphics
import Testing
import simd
@testable import ParabolicKit

@Suite struct FocusBallTests {
    /// Steps as the page does at 120 frames a second, until the ball rests. Returns the seconds it took.
    @discardableResult
    private func settle(_ ball: inout FocusBall, isChosen: Bool) throws -> Double {
        for frame in 0..<1200 {
            var moves = false
            for _ in 0..<4 where ball.step(1 / 480, isChosen: isChosen) { moves = true }
            if !moves { return Double(frame) / 120 }
        }
        Issue.record("The ball never came to rest")
        return .infinity
    }

    @Test func withAProjectItComesToRestLitAtTheFocus() throws {
        var ball = FocusBall()
        let seconds = try settle(&ball, isChosen: true)
        #expect(ball.position == .zero)
        #expect(ball.light == 1)
        #expect(seconds < 2.5)
    }

    @Test(arguments: [0, 0.25, -0.2] as [Float]) func withoutOneItLiesUnlitWhereTheBowlIsLowest(lean: Float) throws {
        var ball = FocusBall()
        let down = simd_normalize(SIMD2(lean, -1))
        ball.down = down
        try settle(&ball, isChosen: false)
        #expect(ball.light == 0)
        #expect(simd_distance(ball.position, GlassBowl.lowestPoint(down: down, radius: FocusBall.radius)) < 0.08)
    }

    @Test func choosingLiftsARestingBallAndLosingTheProjectDropsIt() throws {
        var ball = FocusBall()
        try settle(&ball, isChosen: false)
        try settle(&ball, isChosen: true)
        #expect(ball.position == .zero && ball.light == 1)
        try settle(&ball, isChosen: false)
        #expect(ball.position.y < -0.5 && ball.light == 0)
    }

    @Test func itNeverPassesThroughTheGlass() {
        var ball = FocusBall()
        for step in 0..<4000 {
            // Chosen and dropped again at every stage of the motion.
            _ = ball.step(1 / 480, isChosen: (step / 170).isMultiple(of: 2))
            guard ball.position.x > GlassBowl.arms.lowerBound else { continue }
            #expect(GlassBowl.surface(under: ball.position).distance > FocusBall.radius - 0.01)
        }
    }

    @Test func aNudgeDipsAndReturns() throws {
        var ball = FocusBall()
        try settle(&ball, isChosen: true)
        ball.nudge()
        for _ in 0..<20 { _ = ball.step(1 / 480, isChosen: true) }
        #expect(ball.position.y < -0.05)
        try settle(&ball, isChosen: true)
        #expect(ball.position == .zero)
    }

    /// The page clears its picks as it sends, which mustn't put the ball out on its way.
    @Test(arguments: [0, 0.4, 3]) func aLaunchLeavesFromAnywhereStillLitAndDoesNotComeBack(after seconds: Double) throws {
        var ball = FocusBall()
        for _ in 0..<Int(seconds * 480) { _ = ball.step(1 / 480, isChosen: true) }
        let light = ball.light
        ball.launch()
        #expect(try settle(&ball, isChosen: false) < 0.6)
        #expect(ball.position.y > 13)
        #expect(ball.light == light)
    }

    @Test func reducedMotionFadesInPlace() {
        var ball = StillBall(isChosen: false)
        let down = SIMD2<Float>(0, -1), bowl = ball.position(down: down)
        #expect(ball.opacity == 1 && ball.light == 0)
        var places: Set<SIMD2<Float>> = []
        while ball.step(1 / 120, isChosen: true) { places.insert(ball.position(down: down)) }
        #expect(places == [bowl, .zero])
        #expect(ball.opacity == 1 && ball.light == 1)
    }
}

@Suite struct OpeningLayoutTests {
    @Test func aWidePaneSetsTheProjectsBesideTheGlass() throws {
        let layout = OpeningLayout(size: CGSize(width: 1190, height: 887))
        let glass = try #require(layout.glass)
        #expect(layout.isWide && !layout.isCompact)
        #expect(layout.leading + layout.listWidth < glass.focus.x - 2 * glass.scale)
    }

    @Test func aNarrowPaneSetsThemUnderIt() throws {
        let layout = OpeningLayout(size: CGSize(width: 410, height: 700))
        let glass = try #require(layout.glass)
        #expect(!layout.isWide && layout.isCompact)
        #expect(layout.listTop > glass.focus.y + 1.7 * glass.scale)
        #expect(layout.listTop + layout.maxListHeight < 700 - 150)
    }

    @Test func aSmallPaneKeepsOnlyTheProjects() {
        #expect(OpeningLayout(size: PaneLayout.minPaneSize).glass == nil)
    }

    /// Room for a 30-character name to be told apart.
    @Test(arguments: [560, 600, 820, 899, 900, 1190, 2000] as [CGFloat], [220, 520, 700, 1300] as [CGFloat])
    func theListKeepsAUsefulWidth(width: CGFloat, height: CGFloat) {
        #expect(OpeningLayout(size: CGSize(width: width, height: height)).listWidth >= 180)
    }

    /// Code too small to read is noise, and code too big loses the ball.
    @Test(arguments: [410, 560, 600, 820, 899, 900, 1190, 2000] as [CGFloat], [220, 520, 700, 887, 1300] as [CGFloat])
    func lettersStayReadableAndSmallBesideTheBall(width: CGFloat, height: CGFloat) {
        guard let glass = OpeningLayout(size: CGSize(width: width, height: height)).glass else { return }
        #expect(glass.letterWidth >= 5)
        #expect(2 * CGFloat(FocusBall.radius) * glass.scale >= 4 * glass.letterWidth)
    }
}

@Suite struct GlassTintTests {
    private func theme(accent: String, surface: String = "#111318") -> ThemeFile {
        ThemeFile(name: "Test", colors: [.accent: ColorPair(light: accent, dark: accent),
                                         .surface: ColorPair(light: surface, dark: surface)])
    }

    private func distance(_ a: simd_float3x3, _ b: simd_float3x3) -> Float {
        let d = a - b
        return max(simd_length(d.columns.0), simd_length(d.columns.1), simd_length(d.columns.2))
    }

    @Test(arguments: [false, true]) func theParabolicThemeLeavesTheGlassAsDrawn(dark: Bool) {
        let tint = GlassTint(theme: .parabolic, dark: dark)
        #expect(tint.isDark == dark)
        #expect(distance(tint.turn, simd_float3x3(1)) < 0.001)
    }

    @Test(arguments: ThemeFile.builtIn, [false, true])
    func theTealTurnsToTheAccentsHue(theme: ThemeFile, dark: Bool) throws {
        func accent(_ theme: ThemeFile) throws -> SIMD3<Float> {
            try #require(theme.colors[.accent].flatMap { RGBA(hex: $0.hex(dark: dark)) }).linearP3
        }
        let turned = GlassTint(theme: theme, dark: dark).turn * (try accent(.parabolic)), wanted = try accent(theme)
        func chroma(_ c: SIMD3<Float>) -> SIMD3<Float> { simd_normalize(c - c.sum() / 3) }
        #expect(simd_dot(chroma(turned), chroma(wanted)) > 0.999)
    }

    @Test(arguments: ThemeFile.builtIn, [false, true])
    func theWallIsTheSurfaceAndGraysStayGray(theme: ThemeFile, dark: Bool) throws {
        let tint = GlassTint(theme: theme, dark: dark)
        let surface = try #require(theme.colors[.surface].flatMap { RGBA(hex: $0.hex(dark: dark)) }).linearP3
        #expect(simd_distance(tint.turn * tint.wall, surface * (tint.isDark ? 0.83 : 0.99)) < 0.001)
        #expect(simd_distance(tint.turn * SIMD3<Float>(repeating: 0.7), SIMD3(repeating: 0.7)) < 0.001)
    }

    @Test func aGrayAccentClearsTheGlass() {
        let teal = GlassTint(theme: theme(accent: "#888888"), dark: true).turn * SIMD3<Float>(0.05, 1, 0.8)
        #expect(teal.max() - teal.min() < 0.05)
    }

    @Test func aThemeDarkInBothAppearancesGetsTheDarkStudio() {
        #expect(GlassTint(theme: theme(accent: "#2DD4BF"), dark: false).isDark)
    }
}
