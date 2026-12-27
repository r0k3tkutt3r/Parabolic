import SwiftUI
import ParabolicKit

/// A finished agent on its way out: its dot melts into a drop that runs home along its line, taking the line with it.
struct AgentTreeDropView: View {
    let node: AgentTreeNode
    /// Its parent's center.
    let from: CGPoint
    let to: CGPoint
    let fromReach: CGFloat
    let radius: CGFloat
    @State private var time = 0.0
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        AgentTreeDrop(time: time, from: from, to: to, fromReach: fromReach, radius: radius, color: theme.fill(of: node, in: scheme),
                      ring: theme[.statusFinished], line: theme.treeLine(in: scheme), surface: theme[.surface])
            .onAppear { withAnimation(.linear(duration: AgentTreeExits.travel)) { time = AgentTreeExits.travel } }
    }
}

/// The drop at one moment.
private struct AgentTreeDrop: View, Animatable {
    /// Seconds since it set off.
    var time: Double
    var from: CGPoint
    var to: CGPoint
    let fromReach: CGFloat
    let radius: CGFloat
    let color: Color
    let ring: Color
    let line: Color
    let surface: Color

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData>> {
        get { AnimatablePair(time, AnimatablePair(from.animatableData, to.animatableData)) }
        set {
            time = newValue.first
            from.animatableData = newValue.second.first
            to.animatableData = newValue.second.second
        }
    }

    /// Where on the way it starts and ends. Below 0 it is past the line's end and under its parent, above 1 before the line.
    private static let start = 1.06, end = -0.22

    var body: some View {
        let curve = AgentTreeCurve(from: from, radius: fromReach, to: to, radius: radius + 3)
        let frame = curve.bounds.union(CGRect(origin: from, size: .zero)).union(CGRect(origin: to, size: .zero))
            .insetBy(dx: -radius * 3, dy: -radius * 3).integral
        Canvas { context, _ in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            let way = Self.part(time, 0.14, AgentTreeExits.travel)
            // Lets go slowly and is quickest just before it arrives.
            let run = way * way * (2.2 - 1.2 * way)
            let head = Self.mix(Self.start, Self.end, run)
            drawLine(curve, upTo: min(1, head), in: context)
            if way == 0 { drawDot(in: context) } else { drawDrop(curve, at: head, run: run, way: way, in: context) }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    private func drawLine(_ curve: AgentTreeCurve, upTo end: Double, in context: GraphicsContext) {
        guard end > 0 else { return }
        let path = Path { $0.addLines((0...40).map { curve.point(at: end * Double($0) / 40) }) }
        context.stroke(path, with: .color(line), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }

    /// Leans back from the line before it lets go.
    private func drawDot(in context: GraphicsContext) {
        let pull = sin(.pi * Self.part(time, 0, 0.24))
        var dot = context
        dot.translateBy(x: to.x + pull * radius * 0.56, y: to.y)
        dot.scaleBy(x: 1 + pull * 0.084, y: 1 - pull * 0.14)
        dot.fill(Self.circle(radius), with: .color(surface))
        dot.fill(Self.circle(radius * 0.72), with: .color(color))
        dot.stroke(Self.circle(radius * 0.93), with: .color(ring), lineWidth: radius * 0.14)
    }

    private func drawDrop(_ curve: AgentTreeCurve, at head: Double, run: Double, way: Double, in context: GraphicsContext) {
        let center = place(head, on: curve)
        let size = radius * Self.mix(0.86, 0.55, Self.part(way, 0, 0.5)) * (1 - 0.6 * Self.part(-head, -0.02, 0.22))
        context.fill(Self.circle(size * 3, at: center), with: .radialGradient(
            Gradient(stops: [.init(color: color.opacity(0.3), location: 0), .init(color: color.opacity(0.126), location: 0.35),
                             .init(color: color.opacity(0), location: 1)]), center: center, startRadius: 0, endRadius: size * 3))

        // Longest halfway, and drawn in again by the time it arrives.
        let tail = 0.5 * pow(max(0, sin(.pi * min(1, run))), 0.8), steps = 130
        let drop = Path { path in
            for step in 0...steps {
                let back = Double(step) / Double(steps)
                let width = size * (0.92 * pow(1 - back, 1.35) + 0.08) * (1 - 0.25 * sin(.pi * back))
                path.addPath(Self.circle(max(0.6, width), at: place(min(Self.start, head + tail * back), on: curve)))
            }
        }
        context.fill(drop, with: .color(color))

        let melted = Self.eased(Self.part(time, 0.06, 0.24))
        if melted < 1 {
            context.stroke(Self.circle(radius * Self.mix(0.93, 0.7, melted), at: center), with: .color(ring.opacity(1 - melted)),
                           lineWidth: radius * 0.14)
        }
        var shine = context
        shine.translateBy(x: center.x - size * 0.25, y: center.y - size * 0.35)
        shine.rotate(by: .radians(-0.5))
        shine.fill(Path(ellipseIn: CGRect(x: -size * 0.32, y: -size * 0.18, width: size * 0.64, height: size * 0.36)),
                   with: .color(.white.opacity(0.35 * (1 - Self.part(-head, -0.1, 0.1)))))
    }

    private func place(_ t: Double, on curve: AgentTreeCurve) -> CGPoint {
        func between(_ a: CGPoint, _ b: CGPoint, _ share: Double) -> CGPoint {
            CGPoint(x: Self.mix(a.x, b.x, share), y: Self.mix(a.y, b.y, share))
        }
        if t > 1 { return between(curve.end, to, (t - 1) / (Self.start - 1)) }
        if t < 0 { return between(curve.start, from, t / Self.end) }
        return curve.point(at: t)
    }

    private static func circle(_ radius: CGFloat, at center: CGPoint = .zero) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private static func mix(_ a: Double, _ b: Double, _ share: Double) -> Double { a + (b - a) * share }
    /// How far `value` is from `a` to `b`, 0 to 1.
    private static func part(_ value: Double, _ a: Double, _ b: Double) -> Double { min(1, max(0, (value - a) / (b - a))) }
    private static func eased(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}

/// A ring and a glow around a parent, in the color of the one that just came home.
struct AgentTreeRipple: View {
    let node: AgentTreeNode
    /// The parent's.
    let radius: CGFloat
    @State private var isWide = false
    @State private var isGone = false
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = theme.fill(of: node, in: scheme)
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.5), color.opacity(0.2), color.opacity(0)], center: .center,
                                     startRadius: 0, endRadius: radius * 2.4))
                .frame(width: radius * 4.8, height: radius * 4.8)
            Circle().stroke(color.opacity(0.75), lineWidth: 2)
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(isWide ? 1.9 : 1)
        }
        .opacity(isGone ? 0 : 1)
        .onAppear {
            withAnimation(.timingCurve(0.2, 0.7, 0.3, 1, duration: 0.7)) { isWide = true }
            withAnimation(.linear(duration: 0.7)) { isGone = true }
        }
    }
}

/// A parent's dot gives as one comes home, and settles.
struct TakesIn: ViewModifier {
    let landed: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: AgentTreeExits.landing, trigger: landed) { dot, time in
            let give = exp(-6.5 * time) * sin(19 * time)
            dot.scaleEffect(x: 1 + 0.2 * give, y: 1 - 0.13 * give)
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(AgentTreeExits.landing, duration: AgentTreeExits.landing)
        }
    }
}

extension Animation {
    /// A finished agent's words going, and under Reduce Motion all of it.
    static let treeFade = Animation.easeOut(duration: AgentTreeExits.fade)
}
