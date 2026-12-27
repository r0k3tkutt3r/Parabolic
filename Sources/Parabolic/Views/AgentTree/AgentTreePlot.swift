import SwiftUI
import ParabolicKit

/// The laid-out trees: lines, then pulses and those running home, then dots, which scroll once they don't fit. The
/// arrow keys move between dots and Return opens one.
struct AgentTreePlot: View {
    let trees: [AgentTree]
    let layout: AgentTreeLayout
    let pulses: [AgentTreePulse]
    let exits: AgentTreeExits
    let room: CGSize
    let style: AgentTreeStyle
    let onOpen: (AgentTreeNode.ID) -> Void
    /// The dot the arrow keys are on. nil until they are used.
    @State private var cursor: AgentTreeNode.ID?
    @FocusState private var isFocused: Bool
    @State private var before = Before()
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    /// Where the dots were until the trees changed. Not observed: only what appears next reads it.
    private final class Before { var centers: [AgentTreeNode.ID: CGPoint] = [:] }

    var body: some View {
        let sources = sources
        ScrollViewReader { scroll in
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    lines(from: sources)
                    ForEach(layout.routes(for: pulses)) { AgentTreePulseView(route: $0, style: style) }
                    homecomings
                    if layout.regions.count > 1 { titles }
                    dots(from: sources)
                }
                .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
                .background(alignment: .topLeading) {
                    // One screenful that scrolls with the tree, moved on by whole cells to stay in sight.
                    AgentTreeGrid(size: room).visualEffect { grid, proxy in
                        let cell = AgentTreeGrid.cell, frame = proxy.frame(in: .scrollView)
                        return grid.offset(x: -(frame.minX / cell).rounded(.up) * cell, y: -(frame.minY / cell).rounded(.up) * cell)
                    }
                }
                // Only a change in the trees glides. A window being resized takes them along at once.
                .animation(motion.spring, value: trees)
            }
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            // A tall tree's root is halfway down it.
            .onAppear { if let root = layout.dots.first { scroll.scrollTo(root.id, anchor: UnitPoint(x: 0.1, y: 0.5)) } }
            .onChange(of: cursor) { if let cursor { withAnimation(motion.spring) { scroll.scrollTo(cursor) } } }
        }
        .onChange(of: layout, initial: true) {
            before.centers = Dictionary(layout.dots.map { ($0.id, $0.center) }) { first, _ in first }
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear { isFocused = true }
        .onChange(of: isFocused) {
            // Reached with the keyboard, it shows where it is. A click doesn't need to be told.
            if isFocused, cursor == nil, NSApplication.shared.currentEvent?.type == .keyDown { cursor = layout.dots.first?.id }
        }
        .onKeyPress(.leftArrow) { move(.left) }
        .onKeyPress(.rightArrow) { move(.right) }
        .onKeyPress(.upArrow) { move(.up) }
        .onKeyPress(.downArrow) { move(.down) }
        .onKeyPress(keys: [.return, .space]) { _ in
            guard let cursor, layout.dots.contains(where: { $0.id == cursor }) else { return .ignored }
            onOpen(cursor)
            return .handled
        }
    }

    private func move(_ direction: AgentTreeLayout.Direction) -> KeyPress.Result {
        if let cursor, layout.dots.contains(where: { $0.id == cursor }) {
            self.cursor = layout.dot(direction, of: cursor)?.id ?? cursor
        } else {
            cursor = layout.dots.first?.id
        }
        return .handled
    }

    /// Where each dot that is new comes from: where the nearest dot above it that was already here is now. Empty
    /// as the tree opens.
    private var sources: [AgentTreeNode.ID: CGPoint] {
        var sources = before.centers
        for dot in layout.dots where sources[dot.id] == nil { sources[dot.id] = dot.parent.flatMap { sources[$0] } }
        return sources
    }

    private func lines(from sources: [AgentTreeNode.ID: CGPoint]) -> some View {
        let byID = Dictionary(layout.dots.map { ($0.id, $0) }) { first, _ in first }
        return ForEach(layout.edges) { edge in
            // One that runs home takes its line along.
            if let from = byID[edge.from], let to = byID[edge.to], motion.reduced || !exits.isLeaving(to.id) {
                ArrivingLine(from: from.center, to: to.center, fromRadius: style.reach(from.id), toRadius: style.reach(to.id),
                             source: sources[to.id])
                    .opacity(exits.isLeaving(to.id) ? 0 : 1)
                    .animation(.treeFade, value: exits.isLeaving(to.id))
                    .transition(.asymmetric(insertion: sources[to.id] == nil ? .opacity : .identity, removal: .opacity))
            }
        }
        .accessibilityHidden(true)
    }

    /// Those running home, and what their parents make of the last ones to arrive. The dots lie over both.
    private var homecomings: some View {
        let byID = Dictionary(layout.dots.map { ($0.id, $0) }) { first, _ in first }
        return ZStack(alignment: .topLeading) {
            ForEach(motion.reduced ? [] : layout.dots.filter { exits.isLeaving($0.id) }) { dot in
                if let parent = dot.parent.flatMap({ byID[$0] }) {
                    AgentTreeDropView(node: dot.node, from: parent.center, to: dot.center, fromReach: style.reach(parent.id),
                                      radius: style.radius(dot.id))
                        // It takes over from the dot as it is.
                        .transition(.identity)
                }
            }
            ForEach(exits.landings) { landing in
                if let parent = byID[landing.parent] {
                    AgentTreeRipple(node: landing.node, radius: style.radius(parent.id)).position(parent.center)
                }
            }
        }
        // Of its own size, a ripple that goes would shift the drops.
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func dots(from sources: [AgentTreeNode.ID: CGPoint]) -> some View {
        let width = style.labelWidth(column: column)
        return AtPoints(size: layout.size) {
            ForEach(Array(layout.dots.enumerated()), id: \.element.id) { index, dot in
                AgentTreeDot(dot: dot, spoken: layout.spokenLabel(for: dot), style: style, width: width,
                             isUnderCursor: isFocused && cursor == dot.id, isLeaving: exits.isLeaving(dot.id),
                             landed: exits.landed(on: dot.id)) { onOpen(dot.id) }
                    .modifier(Arrives(from: sources[dot.id], to: dot.center))
                    .id(dot.id)
                    .layoutValue(key: PointKey.self, value: CGPoint(x: dot.center.x - width / 2,
                                                                    y: dot.center.y - AgentTreeDot.top(style)))
                    // A whole new tree has nothing to come out of.
                    .transition(.asymmetric(insertion: sources[dot.id] == nil ? .opacity : .identity,
                                            removal: .scale(scale: 0.4).combined(with: .opacity)))
                    .accessibilitySortPriority(Double(layout.dots.count - index))
            }
        }
    }

    /// Between two columns, as the layout spaced them.
    private var column: CGFloat {
        guard let root = layout.dots.first, let child = layout.dots.first(where: { $0.depth == 1 }) else { return style.roomy.column }
        return child.center.x - root.center.x
    }

    private var titles: some View {
        let roots = Dictionary(layout.dots.enumerated().filter { $1.parent == nil }.map { ($1.id, (index: $0, x: $1.center.x)) }) { first, _ in first }
        return AtPoints(size: layout.size) {
            ForEach(layout.regions) { region in
                Text(region.project)
                    .font(chrome.groupTitle)
                    .foregroundStyle(theme[.textSecondary])
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    // Read just before its root.
                    .accessibilitySortPriority(Double(layout.dots.count - (roots[region.id]?.index ?? 0)) + 0.5)
                    .layoutValue(key: PointKey.self, value: CGPoint(x: (roots[region.id]?.x ?? 0) - style.radius(region.id), y: region.frame.minY + 6))
                    .transition(.opacity)
            }
        }
    }
}

/// The line to a dot from its parent. Its ends move with the dots.
nonisolated struct AgentTreeLine: Shape {
    var from: CGPoint
    var to: CGPoint
    let fromRadius: CGFloat
    let toRadius: CGFloat

    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { AnimatablePair(from.animatableData, to.animatableData) }
        set { from.animatableData = newValue.first; to.animatableData = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let across = abs(to.x - from.x)
        guard across >= 1 else { return Path() }
        // While a new line is still shorter than the dots are wide.
        let share = min(1, across / 2 / (fromRadius + toRadius))
        return AgentTreeCurve(from: from, radius: fromRadius * share, to: to, radius: toRadius * share).path
    }
}

struct AgentTreeLineColor: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.foregroundStyle(contrast == .increased ? theme[.textSecondary] : theme.treeLine(in: scheme))
    }
}

/// Faint graph paper, a few cells larger than the room on every side: a toolbar can lie over the top.
struct AgentTreeGrid: View {
    let size: CGSize
    @Environment(\.theme) private var theme
    nonisolated static let cell: CGFloat = 24
    private static let spare: CGFloat = 4

    var body: some View {
        let cell = Self.cell
        let width = size.width + cell * Self.spare * 2, height = size.height + cell * Self.spare * 2
        Path { path in
            for x in stride(from: 0, through: width, by: cell) { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: height)) }
            for y in stride(from: 0, through: height, by: cell) { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: width, y: y)) }
        }
        .stroke(theme[.textPrimary].opacity(0.045), lineWidth: 1)
        .frame(width: width, height: height)
        .offset(x: -cell * Self.spare, y: -cell * Self.spare)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private nonisolated struct PointKey: LayoutValueKey { static let defaultValue = CGPoint.zero }

/// Puts each view's top left corner at its point. The views keep frames of their own there, which scrolling to one needs.
private nonisolated struct AtPoints: SwiftUI.Layout {
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
            let point = view[PointKey.self]
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}

/// A dot that is new comes out of its source and takes its place. Without one, it is there from the start.
private struct Arrives: ViewModifier {
    @State private var offset: CGSize
    @State private var hasArrived: Bool
    @Environment(\.motion) private var motion

    init(from source: CGPoint?, to center: CGPoint) {
        let offset = source.map { CGSize(width: $0.x - center.x, height: $0.y - center.y) } ?? .zero
        _offset = State(initialValue: offset)
        _hasArrived = State(initialValue: offset == .zero)
    }

    func body(content: Content) -> some View {
        content
            // About the disc rather than the label.
            .scaleEffect(hasArrived ? 1 : 0.4, anchor: UnitPoint(x: 0.5, y: 0.33))
            .opacity(hasArrived ? 1 : 0)
            .offset(offset)
            .onAppear {
                guard !hasArrived else { return }
                withAnimation(motion.spring) { offset = .zero; hasArrived = true }
            }
    }
}

/// A line that grows along with a new dot.
private struct ArrivingLine: View {
    let from: CGPoint
    let to: CGPoint
    let fromRadius: CGFloat
    let toRadius: CGFloat
    /// Where both ends start, until it has arrived.
    @State private var source: CGPoint?
    @Environment(\.motion) private var motion

    init(from: CGPoint, to: CGPoint, fromRadius: CGFloat, toRadius: CGFloat, source: CGPoint?) {
        self.from = from; self.to = to; self.fromRadius = fromRadius; self.toRadius = toRadius
        _source = State(initialValue: source)
    }

    var body: some View {
        AgentTreeLine(from: source ?? from, to: source ?? to, fromRadius: fromRadius, toRadius: toRadius)
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .modifier(AgentTreeLineColor())
            .opacity(source == nil ? 1 : 0)
            .onAppear { if source != nil { withAnimation(motion.spring) { source = nil } } }
    }
}
