import Foundation
import simd

/// The ball in the opening page's glass, moving in the parabola's plane with the focus at the origin.
/// With a project chosen it is held at the focus, lit; without one it lies unlit in the bowl.
public struct FocusBall: Sendable {
    enum Phase: Equatable { case waiting(Float), falling, rolling, held, drawnBack(Float), launched, gone }

    public static let radius: Float = 0.30

    private(set) var phase = Phase.waiting(0.25)
    public private(set) var position = SIMD2<Float>(0, 40)
    public private(set) var velocity = SIMD2<Float>()
    /// How brightly it glows, 0...1.
    public private(set) var light: Float = 0
    /// Down the screen, which leaning the glass turns.
    public var down = SIMD2<Float>(0, -1)
    /// Where it comes in, out of sight above the page.
    public var entry = SIMD2<Float>(3, 5)

    public init() {}

    /// Sends it off along the axis, for good.
    public mutating func launch() {
        guard phase != .launched, phase != .gone else { return }
        phase = .drawnBack(0.06)
    }

    /// A dip, when another project takes the chosen one's place.
    public mutating func nudge() {
        if phase == .held { velocity.y -= 3.2 }
    }

    /// Moves it on by `dt` seconds. Returns whether anything still changes.
    public mutating func step(_ dt: Float, isChosen: Bool) -> Bool {
        switch phase {
        case .waiting(let left):
            phase = left > 0 ? .waiting(left - dt) : .falling
            position = entry
            velocity = down * 9
        case .falling, .rolling:
            return roll(dt, isChosen: isChosen)
        case .held:
            guard isChosen else {
                phase = .falling
                return true
            }
            pull(to: .zero, frequency: 10.5, damping: 0.72, dt)
            let face = GlassBowl.surface(under: position)
            if face.distance < Self.radius {
                position += face.normal * (Self.radius - face.distance)
                velocity -= face.normal * min(simd_dot(velocity, face.normal), 0)
            }
            let arrived = simd_length(position) < 0.0015 && simd_length(velocity) < 0.01
            if arrived {
                position = .zero
                velocity = .zero
            }
            return fade(to: 1, dt) || !arrived
        case .drawnBack(let left):
            pull(to: SIMD2(0, -0.46), frequency: 30, damping: 1, dt)
            phase = left > 0 ? .drawnBack(left - dt) : .launched
        case .launched:
            velocity += SIMD2(-velocity.x * 12, 220) * dt
            position += velocity * dt
            if position.y > 13 { phase = .gone }
        case .gone:
            return false
        }
        return true
    }

    private mutating func roll(_ dt: Float, isChosen: Bool) -> Bool {
        velocity += down * 62 * dt
        position += velocity * dt
        let dims = fade(to: 0, dt)
        let face = GlassBowl.surface(under: position)
        guard face.distance < Self.radius else { return true }
        position += face.normal * (Self.radius - face.distance)
        let into = simd_dot(velocity, face.normal)
        if into < 0 { velocity -= face.normal * into * 1.12 }
        phase = .rolling
        velocity *= exp(-dt * (isChosen ? 0.7 : 2.6))
        let speed = simd_length(velocity)
        if isChosen {
            // Lifted from the top of its first climb, where it has stopped.
            if simd_dot(velocity, SIMD2(down.y, -down.x)) < 0 || speed < 0.6 { phase = .held }
            return true
        }
        let isLevel = abs(simd_dot(down, SIMD2(face.normal.y, -face.normal.x))) < 0.02
        guard speed < 0.05, isLevel else { return true }
        velocity = .zero
        return dims
    }

    private mutating func pull(to target: SIMD2<Float>, frequency: Float, damping: Float, _ dt: Float) {
        velocity += ((target - position) * frequency * frequency - velocity * 2 * damping * frequency) * dt
        position += velocity * dt
    }

    /// Returns whether it still changes.
    private mutating func fade(to target: Float, _ dt: Float) -> Bool {
        light += (target - light) * (1 - exp(-dt * (target > light ? 7 : 12)))
        guard abs(target - light) < 0.002 else { return true }
        light = target
        return false
    }
}

/// The same ball under Reduce Motion: it fades out where it was and in where it goes, and never moves.
public struct StillBall: Sendable {
    /// 0 with no project chosen, 1 with one.
    private var progress: Float

    public init(isChosen: Bool) { progress = isChosen ? 1 : 0 }

    private var isAtFocus: Bool { progress >= 0.5 }
    public var opacity: Float { abs(2 * progress - 1) }
    public var light: Float { isAtFocus ? 1 : 0 }

    public func position(down: SIMD2<Float>) -> SIMD2<Float> {
        isAtFocus ? .zero : GlassBowl.lowestPoint(down: down, radius: FocusBall.radius)
    }

    /// Returns whether it still changes.
    public mutating func step(_ dt: Float, isChosen: Bool) -> Bool {
        let target: Float = isChosen ? 1 : 0
        progress += max(-dt * 3, min(dt * 3, target - progress))
        return progress != target
    }
}
