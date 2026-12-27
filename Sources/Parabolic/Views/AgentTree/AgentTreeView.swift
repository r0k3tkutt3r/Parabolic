import SwiftUI
import ParabolicKit

/// Every agent and subagent at work, over the panes.
struct AgentTreeView: View {
    @Environment(AgentStore.self) private var store

    var body: some View {
        AgentTreeCanvas(trees: store.agentTrees, pulses: store.treePulses) { store.open($0) }
            // The trees are asked for on each streamed word, and are nearly always the same.
            .equatable()
    }
}

/// The tree itself, which needs no store, so previews can draw the samples.
struct AgentTreeCanvas: View, Equatable {
    let trees: [AgentTree]
    let pulses: [AgentTreePulse]
    let onOpen: (AgentTreeNode.ID) -> Void
    /// What is on screen of the trees: a finished agent is on its way out.
    @State private var exits: AgentTreeExits
    /// nil until it is first laid out.
    @State private var room: CGSize?
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    init(trees: [AgentTree], pulses: [AgentTreePulse], onOpen: @escaping (AgentTreeNode.ID) -> Void) {
        self.trees = trees; self.pulses = pulses; self.onOpen = onOpen
        _exits = State(initialValue: AgentTreeExits(trees, at: .now))
    }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.trees == b.trees && a.pulses == b.pulses }

    var body: some View {
        // Not in a GeometryReader, which would leave a step of `exits` undrawn until something else changed.
        ZStack {
            if let room {
                if exits.trees.isEmpty {
                    AgentTreeEmpty().frame(width: room.width, height: room.height)
                        .background(alignment: .topLeading) { AgentTreeGrid(size: room) }
                        .transition(.opacity)
                } else {
                    let style = AgentTreeStyle(chrome)
                    AgentTreePlot(trees: exits.trees,
                                  layout: .fitting(exits.trees, in: room, roomy: style.roomy, tight: style.tight).centered(in: room),
                                  pulses: pulses.filter { !exits.carries($0) }, exits: exits, room: room, style: style, onOpen: onOpen)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
        .animation(motion.spring, value: exits.trees.isEmpty)
        .onChange(of: motion, initial: true) { exits.isStill = motion.reduced }
        .onChange(of: trees) { exits.update(trees, at: .now) }
        .task(id: exits.nextChange) {
            guard let next = exits.nextChange else { return }
            try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow))
            // Not before it is due, whatever the clocks say: nothing would wake it again.
            if !Task.isCancelled { exits.advance(to: max(next, .now)) }
        }
        .background { theme[.surface].ignoresSafeArea() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent Tree")
    }
}

/// Sizes that follow the interface size.
struct AgentTreeStyle: Equatable {
    private let unit: CGFloat

    init(_ chrome: ChromeFonts) { unit = chrome.captionSize / 11 }

    var roomy: AgentTreeLayout.Metrics { metrics(column: 190, row: 92, gap: 44, margin: CGSize(width: 96, height: 64)) }
    /// As close as whole labels go.
    var tight: AgentTreeLayout.Metrics { metrics(column: 128, row: 76, gap: 28, margin: CGSize(width: 60, height: 54)) }

    private func metrics(column: CGFloat, row: CGFloat, gap: CGFloat, margin: CGSize) -> AgentTreeLayout.Metrics {
        .init(column: column * unit, row: row * unit, treeGap: gap * unit,
              margin: CGSize(width: margin.width * unit, height: margin.height * unit))
    }

    /// Room for a label under a dot, leaving a lane between columns for the lines.
    func labelWidth(column: CGFloat) -> CGFloat { (min(column, roomy.column) - 34 * unit).rounded(.down) }

    /// The outside of the outline. An agent has a pane of its own and is larger than what it runs inside it.
    func radius(_ id: AgentTreeNode.ID) -> CGFloat {
        switch id {
        case .agent: 18 * unit
        case .subagent: 12.5 * unit
        case .earlier: 12 * unit
        }
    }

    /// Where a line meets a dot, a hair outside the outline.
    func reach(_ id: AgentTreeNode.ID) -> CGFloat { radius(id) + 3 * unit }
}

extension AgentTreeCurve {
    nonisolated var path: Path {
        Path {
            $0.move(to: start)
            $0.addCurve(to: end, control1: control1, control2: control2)
        }
    }
}

#Preview("Agent tree") {
    AgentTreeCanvas(trees: AgentTreeSamples.all, pulses: AgentTreeSamples.pulses) { _ in }
        .frame(width: 1100, height: 720)
}

#Preview("Smallest window") {
    AgentTreeCanvas(trees: [AgentTreeSamples.deep], pulses: []) { _ in }
        .frame(width: 560, height: 460)
}

#Preview("Many agents") {
    AgentTreeCanvas(trees: [AgentTreeSamples.wide], pulses: []) { _ in }
        .frame(width: 1100, height: 720)
}

#Preview("No trees") {
    AgentTreeCanvas(trees: [], pulses: []) { _ in }
        .frame(width: 560, height: 460)
}
