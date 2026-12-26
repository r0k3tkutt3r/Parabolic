import SwiftUI
import ParabolicKit

/// Every agent and subagent at work, over the panes.
struct AgentTreeView: View {
    @Environment(AgentStore.self) private var store

    var body: some View {
        AgentTreeCanvas(trees: store.agentTrees, pulses: store.treePulses) { store.open($0) }
    }
}

/// The tree itself, which needs no store, so previews can draw the samples.
struct AgentTreeCanvas: View {
    let trees: [AgentTree]
    let pulses: [AgentTreePulse]
    let onOpen: (AgentTreeNode.ID) -> Void

    var body: some View { Color.clear }
}

#Preview("Agent tree") {
    AgentTreeCanvas(trees: AgentTreeSamples.all, pulses: AgentTreeSamples.pulses) { _ in }
        .frame(width: 1100, height: 720)
}
