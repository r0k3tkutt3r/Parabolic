import Foundation

/// Narrows the sidebar's list. It hides rows and changes nothing else: not the order, not the selection.
public struct AgentFilter: Equatable, Sendable {
    /// Words that all have to be in the agent's name, its folder's, or that of the folder it's listed under.
    public var text: String
    public var needsInputOnly: Bool

    public init(text: String = "", needsInputOnly: Bool = false) {
        self.text = text
        self.needsInputOnly = needsInputOnly
    }

    public var isActive: Bool { needsInputOnly || !words.isEmpty }

    private var words: [Substring] { text.split(whereSeparator: \.isWhitespace) }

    func matches(name: String, folders: [String], needsInput: Bool) -> Bool {
        if needsInputOnly, !needsInput { return false }
        return words.allSatisfy { word in ([name] + folders).contains { $0.localizedStandardContains(word) } }
    }
}

extension AgentStore {
    /// Whether the sidebar has its filter field: with more agents than can be taken in at a glance, or a hidden one,
    /// which only the field finds. It stays while it's in use. Asked on every redraw, so what reads transcripts comes last.
    public func showsFilterField(isEditing: Bool) -> Bool {
        sessions.count > 5 || isEditing || sidebarFilter.isActive || !sidebarFilter.text.isEmpty || sessions.contains(where: isHidden)
    }

    public var agentsNeedingInput: Int { sessions.count { $0.status == .awaitingApproval } }

    /// Focuses the agent's pane and scrolls to the oldest card it waits on, deciding nothing.
    public func showRequest(of id: AgentID) {
        guard let agent = session(id), let request = agent.transcript.pendingRequests.first else { return }
        show(request, of: agent)
    }

    /// Goes through the waiting cards in the sidebar's order, starting from the focused agent.
    public func showNextRequest() {
        let agents = sidebarGroups().flatMap(\.agents)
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
        pick(agent.id)
        agent.reveal(row: request.id)
    }
}
