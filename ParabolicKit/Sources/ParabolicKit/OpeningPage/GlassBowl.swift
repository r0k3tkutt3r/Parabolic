import simd

/// The opening page's glass parabola in its own plane, in focal lengths: y = x²/4 − 1, so the focus is the origin.
public enum GlassBowl {
    /// Where the glass ends, as x: its short arm and its long one, which runs off the page.
    public static let arms: ClosedRange<Float> = -2.35...9

    /// How far `point` is above the inner face, and the face's upward normal there.
    static func surface(under point: SIMD2<Float>) -> (distance: Float, normal: SIMD2<Float>) {
        let x = point.x, y = point.y + 1
        func onGlass(_ t: Float) -> Float { min(max(t, arms.lowerBound), arms.upperBound) }
        var t = onGlass(x)
        // Newton's method on the squared distance to (t, t²/4).
        for _ in 0..<8 {
            let slope = t * t * t / 8 + t * (1 - y / 2) - x, curvature = 3 * t * t / 8 + 1 - y / 2
            if curvature > 0.05 { t = onGlass(t - slope / curvature) }
        }
        let normal = simd_normalize(SIMD2(-t / 2, 1))
        return (simd_dot(SIMD2(x - t, y - t * t / 4), normal), normal)
    }

    /// Where a ball of `radius` lies still, with `down` pointing down the screen.
    static func lowestPoint(down: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        let t = -2 * down.x / down.y
        return SIMD2(t, t * t / 4 - 1) + simd_normalize(SIMD2(-t / 2, 1)) * radius
    }
}
