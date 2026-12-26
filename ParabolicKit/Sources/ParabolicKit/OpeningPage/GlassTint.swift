import Foundation
import simd

/// How the opening page's glass takes on a theme. It is drawn in teal; this turns that light to the
/// theme's accent and paints the wall behind it in the theme's own surface color.
public struct GlassTint: Equatable, Sendable {
    /// Which of the art's two studios to light it in, by the surface itself: a theme can be dark in both appearances.
    public let isDark: Bool
    /// Applied to every color drawn. Grays keep their place, so highlights stay white.
    public let turn: simd_float3x3
    /// The wall in linear Display P3, already turned back, so that `turn` lands it on the surface's color.
    public let wall: SIMD3<Float>

    public init(theme: ThemeFile, dark: Bool) {
        let theme = theme.resolved
        func color(_ token: ColorToken, in theme: ThemeFile) -> RGBA { RGBA(hex: theme.colors[token]!.hex(dark: dark))! }
        let surface = color(.surface, in: theme)
        isDark = surface.isDark
        let turn = Self.turn(from: color(.accent, in: .parabolic).linearP3, to: color(.accent, in: theme).linearP3)
        self.turn = turn.applied
        // The lamps bring a dark wall up to its surface's color.
        wall = turn.undone * surface.linearP3 * (isDark ? 0.83 : 0.99)
    }

    /// Turns hue about the gray axis, and mutes it as far as the accent is duller than the teal.
    private static func turn(from teal: SIMD3<Float>, to accent: SIMD3<Float>) -> (applied: simd_float3x3, undone: simd_float3x3) {
        let axis = simd_normalize(SIMD3<Float>(repeating: 1))
        func chroma(_ color: SIMD3<Float>) -> SIMD3<Float> {
            let mean = color.sum() / 3
            return mean > 0 ? (color - mean) / mean : .zero
        }
        let start = chroma(teal), end = chroma(accent)
        // A gray accent would leave nothing to turn back; a trace of color can't be seen.
        let strength = min(max(simd_length(end) / simd_length(start), 0.02), 1)
        let angle = simd_length(end) < 0.001 ? 0
            : atan2(simd_dot(simd_cross(start, end), axis), simd_dot(start, end))
        let gray = simd_float3x3(rows: Array(repeating: SIMD3<Float>(repeating: 1 / 3), count: 3))
        func matrix(_ angle: Float, _ strength: Float) -> simd_float3x3 {
            gray + strength * (simd_float3x3(simd_quatf(angle: angle, axis: axis)) - gray)
        }
        return (matrix(angle, strength), matrix(-angle, 1 / strength))
    }
}

extension RGBA {
    /// White text reads better on it than black.
    var isDark: Bool { luminance < 0.179 }

    var linearP3: SIMD3<Float> {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        return SIMD3(Float(0.8225 * r + 0.1775 * g), Float(0.0332 * r + 0.9668 * g),
                     Float(0.0171 * r + 0.0724 * g + 0.9105 * b))
    }
}
