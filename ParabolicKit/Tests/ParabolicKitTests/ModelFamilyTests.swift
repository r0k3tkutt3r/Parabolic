import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ModelFamilyTests {
    @Test(arguments: [
        ("opus", ModelFamily.opus), ("opus[1m]", .opus), ("Sonnet", .sonnet), ("claude-haiku-5-5", .haiku),
        ("claude-haiku-4-5-20251001", .haiku), ("us.anthropic.claude-sonnet-5-5-v1:0", .sonnet),
        ("CLAUDE-FABLE-5-2", .fable), ("claude-opus-4-6@20250805", .opus),
        ("gpt-5.6-luna", .codex("luna")), ("GPT-6.3-Astra", .codex("astra")), ("gpt-6.2-sol", .codex("sol")),
        ("gpt-6.1-terra", .codex("terra")),
    ])
    func readsAliasesAndFullIds(model: String, family: ModelFamily) {
        // Either harness: an agent that moved to the other one keeps its earlier models' colors.
        for harness in HarnessKind.allCases { #expect(ModelFamily(model: model, harness: harness) == family) }
    }

    /// A family's word inside a longer one isn't the family.
    @Test(arguments: ["console-1", "solar-pro", "gpt-5-resolve", "lunatic", "opusplan", "some-new-model", "gpt-5.6", "gpt-reserve"])
    func otherModelsStayOther(model: String) {
        for harness in HarnessKind.allCases { #expect(ModelFamily(model: model, harness: harness) == .other(model)) }
    }

    @Test func aCodexNameAloneIsCodexsOnlyOnCodex() {
        #expect(ModelFamily(model: "sol", harness: .codex) == .codex("sol"))
        #expect(ModelFamily(model: "my-sol-gateway", harness: .claude) == .other("my-sol-gateway"))
        #expect(ModelFamily(model: nil, harness: .codex) == .other(nil))
    }

    private static let known: [ModelFamily] = [.opus, .sonnet, .haiku, .fable, .codex("sol"), .codex("astra"),
                                               .codex("luna"), .codex("terra"), .other(nil)]
    /// One unknown model for each of the three spare hues.
    private static let unknown: [ModelFamily] = [.other("claude-saga-5"), .other("some-new-model"), .other("qwen")]

    private static var surfaces: [(theme: String, color: RGBA)] {
        ThemeFile.builtIn.flatMap { theme in
            let pair = theme.colors[.surface]!
            return [("\(theme.name) light", RGBA(hex: pair.light)!), ("\(theme.name) dark", RGBA(hex: pair.dark)!)]
        }
    }

    /// The built-in themes get the tones as designed: one that had to be corrected may no longer stand apart.
    @Test func everyFamilyShowsOnEveryBuiltInTranscript() throws {
        let black = try #require(RGBA(hex: "#000000")), white = try #require(RGBA(hex: "#FFFFFF"))
        for (theme, surface) in Self.surfaces {
            for family in Self.known + Self.unknown {
                let color = family.fill(on: surface)
                let ratio = RGBA.contrast(color, on: surface)
                #expect(ratio >= 3, "\(family) on \(theme): \(ratio)")
                #expect(color == family.fill(on: surface.luminance < 0.179 ? black : white), "\(family) was corrected on \(theme)")
            }
        }
    }

    /// Custom themes can put anything behind the tree.
    @Test func everyFamilyShowsOnAnyBackgroundAndKeepsItsHue() throws {
        let steps = stride(from: 0.0, through: 1, by: 1.0 / 7)
        let grid = steps.flatMap { r in steps.flatMap { g in steps.map { RGBA(red: r, green: g, blue: $0) } } }
        let grays = (0...255).map { RGBA(red: Double($0) / 255, green: Double($0) / 255, blue: Double($0) / 255) }
        let black = try #require(RGBA(hex: "#000000")), white = try #require(RGBA(hex: "#FFFFFF"))
        for family in Self.known + Self.unknown {
            let dark = family.fill(on: black), light = family.fill(on: white)
            for background in grid + grays {
                let color = family.fill(on: background)
                #expect(RGBA.contrast(color, on: background) >= 3, "\(family) on \(background.hex)")
                if family == .other(nil) {
                    #expect(color.red == color.green && color.green == color.blue, "neutral on \(background.hex)")
                } else {
                    let hue = Self.hue(color)
                    let off = [dark, light].map { abs((hue.degrees - Self.hue($0).degrees + 540).truncatingRemainder(dividingBy: 360) - 180) }
                    // Not washed out to white or black either.
                    #expect(off.min()! < 1 && hue.chroma > 0.05, "\(family) on \(background.hex) became \(color.hex)")
                }
            }
        }
    }

    private static func hue(_ color: RGBA) -> (degrees: Double, chroma: Double) {
        let (r, g, b) = (color.red, color.green, color.blue)
        let high = max(r, g, b), chroma = high - min(r, g, b)
        guard chroma > 0 else { return (0, 0) }
        let sixth = high == r ? (g - b) / chroma : high == g ? (b - r) / chroma + 2 : (r - g) / chroma + 4
        return (sixth * 60, chroma)
    }

    /// OKLab ×100 under Machado et al. (2009) at full severity. Labels also name the model, so color-blind pairs
    /// need 7 (over the floor of 6, under the 8 color alone needs); nine 3:1 colors left 12, not 15, for full vision.
    @Test func familiesStayApartForColorBlindEyesToo() {
        let visions: [(name: String, matrix: [[Double]], minimum: Double)] = [
            ("normal", [[1, 0, 0], [0, 1, 0], [0, 0, 1]], 12),
            ("protanopia", [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]], 7),
            ("deuteranopia", [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]], 7),
            ("tritanopia", [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]], 7),
        ]
        for (theme, surface) in Self.surfaces {
            for vision in visions {
                let seen = Self.known.map { Self.oklab($0.fill(on: surface), through: vision.matrix) }
                for i in seen.indices {
                    for j in seen.indices where j > i {
                        let distance = 100 * zip(seen[i], seen[j]).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
                        #expect(distance >= vision.minimum,
                                "\(Self.known[i]) and \(Self.known[j]), \(vision.name) on \(theme): \(distance)")
                    }
                }
            }
        }
    }

    private static func oklab(_ color: RGBA, through matrix: [[Double]]) -> [Double] {
        let linear = [color.red, color.green, color.blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let seen = matrix.map { row in min(max(zip(row, linear).map(*).reduce(0, +), 0), 1) }
        let cones = [[0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566],
                     [0.0883024619, 0.2817188376, 0.6299787005]].map { row in cbrt(zip(row, seen).map(*).reduce(0, +)) }
        return [[0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099],
                [0.0259040371, 0.7827717662, -0.8086757660]].map { row in zip(row, cones).map(*).reduce(0, +) }
    }

    /// Pinned: a hue from `Hasher` would change from launch to launch.
    @Test func anUnknownModelKeepsItsHue() throws {
        let black = try #require(RGBA(hex: "#000000"))
        #expect(Self.unknown.map { $0.fill(on: black).hex } == ["#BEAC3D", "#84BF4B", "#E773D1"])
        #expect(ModelFamily.other("Qwen").fill(on: black) == ModelFamily.other("qwen").fill(on: black))
    }

    @Test(arguments: [
        ("claude-haiku-5-5", "Haiku 5.5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("opus", "Opus"), ("opus[1m]", "Opus"),
        ("claude-fable-5[1m]", "Fable 5"), ("us.anthropic.claude-sonnet-5-5-v1:0", "Sonnet 5.5"),
        ("claude-3-5-sonnet-20241022", "Sonnet 3.5"), ("gpt-6.3-astra", "GPT-6.3 Astra"), ("GPT-6.2-Sol", "GPT-6.2 Sol"),
        ("gpt-5.6", "GPT-5.6"), ("some-new-model", "some-new-model"), ("gpt-5.1-codex-mini", "gpt-5.1-codex-mini"),
        ("gpt-reserve", "gpt-reserve"), ("my-opus-tune", "my-opus-tune"), ("claude-saga-5", "claude-saga-5"),
    ])
    func namesModelsAsALabelShowsThem(model: String, label: String) {
        #expect(ModelFamily.label(for: model) == label)
    }
}
