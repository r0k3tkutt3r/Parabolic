import SwiftUI
import ParabolicKit
import ThinkingOrbs

/// The app's mark: the icon's parabola and ball, tinted by the theme.
struct BrandMark: View {
    var size: CGFloat = 22
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            Image(.brandCurve).resizable().foregroundStyle(theme[.accent])
            Image(.brandBall).resizable().foregroundStyle(theme[.textPrimary])
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The highlights that may show now, by the setting in Appearance and the Mac's accessibility settings.
@propertyWrapper struct AllowedHighlights: DynamicProperty {
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.motion) private var motion
    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var wrappedValue: Highlights {
        Highlights(isOn: settings?.showsHighlights ?? true, increasesContrast: contrast == .increased,
                   reducesTransparency: reducesTransparency, reducesMotion: motion.reduced || systemReducesMotion)
    }
}

extension Theme {
    /// The accent's fill: a gradient, or the accent alone without highlights.
    func accentFill(_ highlights: Highlights, from start: UnitPoint = .leading, to end: UnitPoint = .trailing) -> AnyShapeStyle {
        guard highlights.accents else { return AnyShapeStyle(self[.accent]) }
        let pair = file.accentGradientEnd
        let light = NSColor(hex: pair.light) ?? .textColor, dark = NSColor(hex: pair.dark) ?? .textColor
        // Resolved on the render thread too, as the theme's own colors are.
        let last = Color(nsColor: NSColor(name: nil) { @Sendable appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
        return AnyShapeStyle(LinearGradient(colors: [self[.accent], last], startPoint: start, endPoint: end))
    }
}

/// A chrome symbol aligned with neighboring action labels and symbols.
struct InterfaceSymbol: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .frame(width: Layout.symbolColumn)
            .accessibilityHidden(true)
    }
}

/// A rounded square holding a symbol: the visual unit for agents, tools and suggestions.
struct IconTile: View {
    private enum Glyph { case symbol(String), logo(HarnessKind) }
    private let glyph: Glyph
    private let size: CGFloat
    private let tint: ColorToken?
    @Environment(\.theme) private var theme

    init(symbol: String, size: CGFloat = 24, tint: ColorToken? = nil) {
        glyph = .symbol(symbol); self.size = size; self.tint = tint
    }

    init(harness: HarnessKind, size: CGFloat = 24) {
        glyph = .logo(harness); self.size = size; tint = nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        Group {
            switch glyph {
            case .symbol(let name): Image(systemName: name).font(.system(size: size * 0.48, weight: .medium))
            case .logo(let harness): HarnessLogo(kind: harness, side: size * 0.5)
            }
        }
            .foregroundStyle(tint.map { theme[$0] } ?? theme[.textSecondary])
            .frame(width: size, height: size)
            .background(tint.map { theme[$0].opacity(0.14) } ?? theme[.cardFill], in: shape)
            .overlay(shape.strokeBorder(tint.map { theme[$0].opacity(0.28) } ?? theme[.cardStroke]))
            .accessibilityHidden(true)
    }
}

/// A provider's mark, in the surrounding text's color. It is as tall as caption text unless given a side.
struct HarnessLogo: View {
    let kind: HarnessKind
    var side: CGFloat?
    @Environment(\.chrome) private var chrome

    var body: some View {
        let side = side ?? chrome.captionSize
        Image(decorative: kind.logo)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
    }
}

/// A state's symbol in its color. Working is an animated ring, held still under Reduce Motion.
struct StateSymbol: View {
    let state: AgentDisplayState
    var size: CGFloat = 12
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        Group {
            if case .working(let activity, _) = state {
                ThinkingOrb(activity.orb, size: .small, diameter: size, isPaused: motion.reduced)
            } else {
                Image(systemName: state.symbol).font(.system(size: size * 0.85, weight: .semibold))
            }
        }
        .foregroundStyle(theme[state.colorToken])
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// An agent's harness tile with its state's symbol in one corner, and a dot in the other while a
/// turn that ended is unread.
struct AgentAvatar: View {
    let harness: HarnessKind
    let state: AgentDisplayState
    var isUnread = false
    var size: CGFloat = 28
    /// Stands in for the state in the hover text, where a row has more to say.
    var tooltip: String?
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @AllowedHighlights private var highlights

    var body: some View {
        let badge = max(size * 0.42, 9)
        IconTile(harness: harness, size: size)
            .background {
                if state.needsInput, highlights.glows {
                    RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                        .fill(theme[.statusAwaiting].opacity(0.5))
                        // A wider one is cut off at the edge of a sidebar row.
                        .blur(radius: 5)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                StateSymbol(state: state, size: badge)
                    .padding(1.5)
                    .background(theme[.sidebar], in: .circle)
                    .offset(x: badge * 0.35, y: badge * 0.35)
            }
            .overlay(alignment: .topTrailing) {
                if isUnread {
                    Circle()
                        .fill(theme[state.colorToken])
                        .frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(theme[.sidebar], lineWidth: 1))
                        .offset(x: 2.5, y: -2.5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(motion.spring, value: state.symbol)
            .animation(motion.spring, value: isUnread)
            .help(tooltip ?? state.fullLabel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isUnread ? "\(state.label), unread" : state.label)
    }
}

/// The state in words. While cards wait, it is a button that scrolls to the oldest, deciding nothing.
struct StateText: View {
    let state: AgentDisplayState
    let agent: AgentID
    var tooltip: String?
    /// Stands in for the words where they don't fit.
    var symbolSize: CGFloat?
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        if state.needsInput {
            Button { store.showRequest(of: agent) } label: { text.contentShape(.rect) }
                .buttonStyle(.plain)
                .help(tooltip ?? "Show what it's waiting for")
                .accessibilityHint("Shows the request without answering it")
        } else {
            text.help(tooltip ?? state.fullLabel)
        }
    }

    @ViewBuilder private var text: some View {
        if let symbolSize {
            StateSymbol(state: state, size: symbolSize)
                .accessibilityHidden(false)
                .accessibilityLabel(state.fullLabel)
        } else {
            Text(state.label)
                .font(chrome.status)
                .foregroundStyle(theme[state.colorToken])
                .lineLimit(1)
        }
    }
}

/// The focused agent's state in the toolbar.
struct StatusPill: View {
    let state: AgentDisplayState
    let agent: AgentID
    /// Off, the state is only its symbol, with the label in its help.
    var showsLabel = true

    var body: some View {
        if showsLabel {
            HStack(spacing: Layout.iconSpacing) {
                StateSymbol(state: state, size: 14)
                StateText(state: state, agent: agent)
            }
        } else {
            StateText(state: state, agent: agent, tooltip: state.fullLabel, symbolSize: 14)
        }
    }
}

/// The fill behind a row or a row-like button.
struct RowHighlight: View {
    let fill: ColorToken?
    /// Half as strong at the trailing edge.
    var fades = false
    @Environment(\.theme) private var theme

    var body: some View {
        if let fill {
            let shape = RowButtonStyle.shape
            shape.fill(LinearGradient(colors: [theme[fill], theme[fill].opacity(fades ? 0.5 : 1)],
                                      startPoint: .leading, endPoint: .trailing))
                .overlay {
                    // In light mode and in Matrix, the fill alone is the sidebar's color or close to it.
                    if fill == .cardFill { shape.strokeBorder(theme[.cardStroke]) }
                }
        }
    }
}

/// A button whose whole frame highlights and takes clicks: sidebar rows, tool rows and small icon buttons.
struct RowButtonStyle: ButtonStyle {
    static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    var rest: ColorToken?
    var hover = ColorToken.cardFill
    /// Draws a faint accent border while the pointer is over the button.
    var accentsHover = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, rest: rest, hover: hover, accentsHover: accentsHover)
    }

    private struct Row: View {
        let configuration: Configuration
        let rest: ColorToken?
        let hover: ColorToken
        let accentsHover: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.theme) private var theme
        @AllowedHighlights private var highlights

        var body: some View {
            configuration.label
                .background { RowHighlight(fill: fill) }
                .overlay {
                    if accentsHover, hovering, isEnabled, highlights.accents {
                        RowButtonStyle.shape.strokeBorder(theme[.accent].opacity(0.5))
                    }
                }
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(RowButtonStyle.shape)
                .onHover { hovering = $0 }
        }

        private var fill: ColorToken? {
            if !isEnabled { nil } else if configuration.isPressed { .selection } else { hovering ? hover : rest }
        }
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
