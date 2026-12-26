import Foundation

extension AgentStore {
    public func toggleTree() { isTreeOpen.toggle() }

    /// Leaves the tree for a dot: its agent's pane, and for a subagent also the card of the call that started it.
    public func open(_ dot: AgentTreeNode.ID) {}
}
