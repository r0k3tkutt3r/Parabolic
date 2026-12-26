import Foundation

extension AgentStore {
    public func toggleTree() { isTreeOpen.toggle() }

    /// Back to the panes as they were.
    public func closeTree() {
        // Closing marks the focused agent seen, which only a tree that was open calls for.
        if isTreeOpen { isTreeOpen = false }
    }

    /// The user chose an agent: shows its pane and leaves the tree. One removed a moment ago changes nothing.
    public func pick(_ id: AgentID) {
        guard session(id) != nil else { return }
        // Before closing, so only the agent picked counts as seen, not the one focused under the tree.
        arrange { $0.show(id) }
        closeTree()
    }

    /// Leaves the tree for a dot: its agent's pane, and for a subagent also what it asks, or the card of the call that started it.
    public func open(_ dot: AgentTreeNode.ID) {
        guard let agent = session(dot.owner) else { return }
        pick(agent.id)
        guard case .subagent(_, let call) = dot else { return }
        let request = agent.transcript.subagentRequests[call]?.first?.id
        agent.reveal(row: request ?? Self.card(of: call, among: agent.transcript.subagents))
    }

    /// The call whose card holds this one's: a subagent started by another has no row of its own.
    private static func card(of call: String, among subagents: [Subagent]) -> String {
        var card = call, seen: Set = [call]
        // `seen` ends the walk when saved parents form a circle.
        while let parent = subagents.first(where: { $0.id == card })?.parentID, seen.insert(parent).inserted { card = parent }
        return card
    }
}
