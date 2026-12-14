import SwiftUI
import ParabolicKit
import ThinkingOrbs

/// The app's mark: a parabola's arc with its vertex marked.
struct BrandMark: View {
    var size: CGFloat = 22
    var lineWidth: CGFloat?
    @Environment(\.theme) private var theme

    var body: some View {
        Canvas { context, canvas in
            let w = canvas.width, h = canvas.height
            var arc = Path()
            let steps = 32
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = t * w
                let u = (t - 0.5) * 2
                let y = h * 0.18 + (h * 0.66) * (1 - u * u)
                let point = CGPoint(x: x, y: h - y)
                i == 0 ? arc.move(to: point) : arc.addLine(to: point)
            }
            let stroke = lineWidth ?? max(1.5, w / 11)
            context.stroke(arc, with: .color(theme[.accent]),
                           style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
            let r = stroke * 1.15
            let vertex = CGRect(x: w / 2 - r, y: h - h * 0.84 - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: vertex), with: .color(theme[.textPrimary]))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A rounded square holding a symbol: the visual unit for agents, tools and suggestions.
struct IconTile: View {
    let symbol: String
    var size: CGFloat = 24
    var tint: ColorToken?
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(tint.map { theme[$0] } ?? theme[.textSecondary])
            .frame(width: size, height: size)
            .background(tint.map { theme[$0].opacity(0.14) } ?? theme[.cardFill], in: shape)
            .overlay(shape.strokeBorder(tint.map { theme[$0].opacity(0.28) } ?? theme[.cardStroke]))
            .accessibilityHidden(true)
    }
}

/// An agent's harness tile with its status as a badge in the corner.
struct AgentAvatar: View {
    let harness: HarnessKind
    let status: AgentStatus
    /// Overrides the status colour, so an agent waiting on a look reads the same here as on its pane.
    var attention: Attention? = nil
    var size: CGFloat = 28
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        IconTile(symbol: harness.symbol, size: size)
            .overlay(alignment: .bottomTrailing) {
                Circle()
                    .fill(theme[attention?.token ?? status.colorToken])
                    .frame(width: size * 0.32, height: size * 0.32)
                    .overlay(Circle().strokeBorder(theme[.sidebar], lineWidth: 2))
                    .offset(x: size * 0.08, y: size * 0.08)
                    .symbolEffect(.pulse, isActive: status == .working && !motion.reduced)
            }
            .help(attention?.label ?? status.label)
    }
}

/// The agent's state in words, tinted by status.
struct StatusPill: View {
    let status: AgentStatus
    var activity: AgentActivity? = nil
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 6) {
            if status == .working, let activity {
                ThinkingOrb(activity.orb, size: .small, diameter: 14, isPaused: motion.reduced)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(theme[status.colorToken])
                    .frame(width: 7, height: 7)
            }
            Text(status.label)
                .font(.callout.weight(.medium))
                .foregroundStyle(theme[.textSecondary])
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A button that lifts a tint on hover, for cards and chips that aren't standard controls.
struct HoverCardStyle: ButtonStyle {
    var radius: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        HoverCardBody(configuration: configuration, radius: radius)
    }

    private struct HoverCardBody: View {
        let configuration: Configuration
        let radius: CGFloat
        @State private var hovering = false
        @Environment(\.theme) private var theme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            configuration.label
                .background(theme[hovering ? .userBubble : .cardFill], in: shape)
                .overlay(shape.strokeBorder(theme[hovering ? .accent : .cardStroke].opacity(hovering ? 0.6 : 1)))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
    }
}
