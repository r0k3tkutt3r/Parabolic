import Foundation

/// Narrows the sidebar's list. It hides rows and changes nothing else: not the order, not the selection.
public struct AgentFilter: Equatable, Sendable {
    /// Words that all have to be in the agent's or its project's name.
    public var text: String
    public var needsInputOnly: Bool

    public init(text: String = "", needsInputOnly: Bool = false) {
        self.text = text
        self.needsInputOnly = needsInputOnly
    }

    public var isActive: Bool { needsInputOnly || !words.isEmpty }

    private var words: [Substring] { text.split(whereSeparator: \.isWhitespace) }

    func matches(name: String, project: String, needsInput: Bool) -> Bool {
        if needsInputOnly, !needsInput { return false }
        return words.allSatisfy { name.localizedStandardContains($0) || project.localizedStandardContains($0) }
    }
}

extension AgentStore {
    public func agents(in workspace: Workspace, matching filter: AgentFilter) -> [AgentSession] {
        let agents = agents(in: workspace)
        guard filter.isActive else { return agents }
        return agents.filter {
            filter.matches(name: $0.record.name, project: workspace.name, needsInput: $0.status == .awaitingApproval)
        }
    }

    public var agentsNeedingInput: Int { sessions.count { $0.status == .awaitingApproval } }

    /// Focuses the agent's pane and scrolls to the oldest card it waits on, deciding nothing.
    public func showRequest(of id: AgentID) {
        guard let agent = session(id), let request = agent.transcript.pendingRequests.first else { return }
        show(request, of: agent)
    }

    /// Goes through the waiting cards in the sidebar's order, starting from the focused agent.
    public func showNextRequest() {
        let agents = workspaces.flatMap(agents(in:))
        let requests = agents.enumerated().flatMap { index, agent in
            agent.transcript.pendingRequests.map { (index: index, agent: agent, request: $0) }
        }
        guard !requests.isEmpty else { return }
        let focused = layout.focusedAgent
        let next: Int
        if let shown = requests.firstIndex(where: { $0.agent.id == focused && $0.agent.rowReveal?.row == $0.request.id }) {
            next = (shown + 1) % requests.count
        } else {
            let start = agents.firstIndex { $0.id == focused } ?? 0
            next = requests.firstIndex { $0.index >= start } ?? 0
        }
        show(requests[next].request, of: requests[next].agent)
    }

    private func show(_ request: PendingRequest, of agent: AgentSession) {
        arrange { $0.show(agent.id) }
        agent.reveal(row: request.id)
    }
}
