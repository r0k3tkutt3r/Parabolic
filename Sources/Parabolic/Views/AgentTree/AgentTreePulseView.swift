import SwiftUI
import ParabolicKit

/// A message on its way: one soft glow along the line, in the sender's color. Two dots without a line get a dashed
/// one while it lasts.
struct AgentTreePulseView: View {
    let route: AgentTreeLayout.Route
    let style: AgentTreeStyle
    @State private var progress = 0.0
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.motion) private var motion

    var body: some View {
        AgentTreeGlow(progress: progress, from: route.from.center, to: route.to.center, fromRadius: style.reach(route.from.id),
                      toRadius: style.reach(route.to.id), color: theme.fill(of: route.from.node, in: scheme),
                      dash: route.followsLine ? nil : theme[.textTertiary],
                      staysStill: motion.reduced)
            .onAppear { withAnimation(motion.pulse(delay: Double(min(route.queue, 2)) * 0.12)) { progress = 1 } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A pulse at one moment.
struct AgentTreeGlow: View, Animatable {
    /// 0 as it leaves and 1 once it has arrived and faded.
    var progress: Double
    var from: CGPoint
    var to: CGPoint
    let fromRadius: CGFloat
    let toRadius: CGFloat
    let color: Color
    /// The color of the dashes where the tree has no line.
    let dash: Color?
    let staysStill: Bool

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData>> {
        get { AnimatablePair(progress, AnimatablePair(from.animatableData, to.animatableData)) }
        set {
            progress = newValue.first
            from.animatableData = newValue.second.first
            to.animatableData = newValue.second.second
        }
    }

    /// How much of the line lights up behind the front.
    private static let tail = 0.42

    var body: some View {
        let curve = AgentTreeCurve(from: from, radius: fromRadius, to: to, radius: toRadius)
        // As small as the curve and its glow: the tree can be many screens large.
        let frame = curve.bounds.insetBy(dx: -20, dy: -20).integral
        Canvas { context, _ in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            let path = curve.path
            // Comes up at once and goes slowly.
            let light = min(1, progress / 0.12) * min(1, (1 - progress) / 0.3)
            if let dash {
                context.stroke(path, with: .color(dash.opacity(light)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [1, 5]))
            }
            if staysStill {
                draw(path, light, in: context)
            } else {
                // Leaves and arrives gently, and the tail runs in after the front.
                let eased = progress * progress * (3 - 2 * progress)
                let front = eased * (1 + Self.tail)
                let steps = 24
                for step in 0..<steps {
                    let a = front - Self.tail * Double(steps - step) / Double(steps), b = a + Self.tail / Double(steps)
                    guard b > 0, a < 1 else { continue }
                    let strength = pow(Double(step + 1) / Double(steps), 1.6) * min(1, Double(steps - step) / 4)
                    draw(path.trimmedPath(from: max(0, a), to: min(1, b + 0.004)), strength, in: context)
                }
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    /// A bright core with light around it.
    private func draw(_ path: Path, _ strength: Double, in context: GraphicsContext) {
        var glow = context
        glow.addFilter(.blur(radius: 5))
        glow.stroke(path, with: .color(color.opacity(0.6 * strength)), lineWidth: 9)
        context.stroke(path, with: .color(color.opacity(strength)), lineWidth: 2.5)
    }
}
