import SwiftUI
import ParabolicKit

/// One agent, subagent or fold of earlier subagents: a disc in its model's color, an outline in its status's, and
/// its name and model underneath.
struct AgentTreeDot: View {
    let dot: AgentTreeLayout.Dot
    let spoken: String
    let style: AgentTreeStyle
    let width: CGFloat
    let isUnderCursor: Bool
    /// Its mark is a drop on its way home by now, or fades under Reduce Motion.
    let isLeaving: Bool
    /// How many have come home to it.
    let landed: Int
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    private var isAgent: Bool { if case .agent = dot.id { true } else { false } }

    /// From the button's top to the dot's center: every dot has the large one's room.
    static func top(_ style: AgentTreeStyle) -> CGFloat { style.reach(.agent(AgentID())) + 3 }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                AgentTreeMark(node: dot.node, radius: style.radius(dot.id))
                    .opacity(isLeaving ? 0 : 1)
                    .animation(motion.reduced ? .treeFade : nil, value: isLeaving)
                    .modifier(TakesIn(landed: landed))
                    .scaleEffect(isHovered ? 1.08 : 1)
                    .frame(height: Self.top(style) + style.radius(dot.id), alignment: .bottom)
                    // Its light falls over the label's background.
                    .zIndex(1)
                if case .earlier = dot.id {} else {
                    label
                        .opacity(isLeaving ? 0 : 1)
                        .animation(.treeFade, value: isLeaving)
                }
            }
            .frame(width: width)
            .padding(.bottom, 5)
            .background { highlight }
            .contentShape(.rect(cornerRadius: Layout.cardRadius))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isLeaving)
        // The whole tree is one stop for Tab, and the arrow keys go from dot to dot.
        .focusable(false)
        .onHover { isHovered = $0 }
        .animation(motion.spring, value: isHovered)
        .help(dot.node.summary.joined(separator: "\n"))
        .accessibilityLabel(spoken)
        .accessibilityHint(isAgent ? "Opens its pane" : "Opens the pane of the agent that runs it")
    }

    private var label: some View {
        VStack(spacing: 1) {
            Text(dot.node.name)
                .font(isAgent ? chrome.name : chrome.status)
                .foregroundStyle(theme[isAgent || isHovered ? .textPrimary : .textSecondary])
            if let model = dot.node.model {
                Text(ModelFamily.label(for: model))
                    .font(chrome.caption)
                    .foregroundStyle(theme[.textTertiary])
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 4)
        // Lines to a far row pass behind the words.
        .background(theme[.surface].opacity(isHovered || isUnderCursor ? 0 : 0.88), in: .rect(cornerRadius: 4))
    }

    /// Square, so neither the pointer nor the keyboard is taken for a status.
    @ViewBuilder private var highlight: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        if isHovered || isUnderCursor { shape.fill(theme[.selection]) }
        if isUnderCursor { shape.strokeBorder(theme[.accent], lineWidth: 2) }
    }
}

/// The dot without its label.
struct AgentTreeMark: View {
    let node: AgentTreeNode
    /// To the outside of the outline.
    let radius: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chrome) private var chrome
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiates
    @AllowedHighlights private var highlights

    private var line: CGFloat { radius * (node.status == .idle ? 0.09 : 0.14) }

    var body: some View {
        ZStack {
            if case .earlier = node.id {
                Circle().fill(theme[.cardFill])
                Circle().strokeBorder(theme[.statusIdle], style: StrokeStyle(lineWidth: 1, dash: [2, 2.5]))
                Text(node.name)
                    .font(chrome.caption.monospacedDigit())
                    .foregroundStyle(theme[.textSecondary])
                    .minimumScaleFactor(0.6)
                    .padding(3)
            } else {
                // Keeps the gap clear of the light behind an outline.
                Circle().fill(theme[.surface])
                Circle().fill(theme.fill(of: node, in: scheme)).padding(radius * 0.28)
                AgentTreeOutline(status: node.status, width: line)
            }
        }
        .frame(width: radius * 2, height: radius * 2)
        .background {
            if node.status == .awaiting, highlights.glows {
                Circle()
                    .fill(RadialGradient(colors: [theme[.statusAwaiting].opacity(0.5), theme[.statusAwaiting].opacity(0)], center: .center,
                                         startRadius: radius * 0.9, endRadius: radius * 1.45))
                    .padding(-radius * 0.45)
            }
        }
        .overlay(alignment: .topTrailing) {
            if differentiates || contrast == .increased, let symbol = node.status.symbol {
                Image(systemName: symbol)
                    .font(.system(size: radius * 0.62, weight: .bold))
                    .foregroundStyle(theme[node.status.colorToken])
                    .padding(1)
                    .background(theme[.surface], in: .circle)
                    .offset(x: radius * 0.3, y: -radius * 0.3)
            }
        }
    }

}

extension Theme {
    /// A dot's color: its model's, as it reads on this theme's background.
    func fill(of node: AgentTreeNode, in scheme: ColorScheme) -> Color {
        Color(ModelFamily(model: node.model, harness: node.harness).fill(on: value(.surface, in: scheme)))
    }

    /// Quieter than the outlines, and opaque: lines that share a start would add up.
    func treeLine(in scheme: ColorScheme) -> Color {
        Color(value(.surface, in: scheme).mixed(with: value(.textTertiary, in: scheme), amount: 0.6))
    }

    /// A theme's file has every color, and each parses.
    private func value(_ token: ColorToken, in scheme: ColorScheme) -> RGBA { RGBA(hex: file.colors[token]!.hex(dark: scheme == .dark))! }
}

private extension Color {
    init(_ rgba: RGBA) { self.init(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue) }
}

/// The status as a ring. While working, a bright stretch goes around it, or rests under Reduce Motion.
private struct AgentTreeOutline: View {
    let status: AgentTreeNode.Status
    let width: CGFloat
    @State private var isTurning = false
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        let color = theme[status.colorToken]
        if status == .working {
            ZStack {
                Circle().strokeBorder(color.opacity(0.35), lineWidth: width)
                Circle().strokeBorder(AngularGradient(colors: [color.opacity(0), color], center: .center), lineWidth: width)
                    .rotationEffect(.degrees(isTurning ? 270 : -90))
                    .animation(motion.outline, value: isTurning)
            }
            .onAppear { isTurning = !motion.reduced }
            .onChange(of: motion) { isTurning = !motion.reduced }
        } else {
            Circle().strokeBorder(color, lineWidth: width)
        }
    }
}

extension AgentTreeNode.Status {
    /// For people who can't use the color, as the sidebar has them. Idle needs none.
    var symbol: String? {
        switch self {
        case .idle: nil
        case .working: "ellipsis.circle.fill"
        case .awaiting: "hand.raised.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

extension Motion {
    /// A working outline's turn, for as long as it works.
    var outline: Animation? { reduced ? nil : .linear(duration: 2.8).repeatForever(autoreverses: false) }
    /// A pulse's run. Under Reduce Motion too, where it only changes how bright a line is.
    func pulse(delay: Double) -> Animation { .linear(duration: 0.95).delay(delay) }
}
