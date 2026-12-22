import Foundation

/// Each agent has one terminal at most. Hiding it keeps its shell running; closing its pane ends the shell.
extension AgentStore {
    public var showsTerminal: Bool { panelAgent.map { layout.shows(.terminal($0.id)) } ?? false }

    /// Why the terminal can't be shown; nil when it can be shown or hidden.
    public var terminalRefusal: PaneLayout.Refusal? {
        guard let agent = panelAgent?.id else { return nil }
        var opened = layout
        return opened.open(.terminal(agent), beside: agent, in: paneRoom)
    }

    /// False without an agent, or when the grid has no room left.
    public var canToggleTerminal: Bool { panelAgent != nil && terminalRefusal == nil }

    /// Shows the focused agent's terminal and gives it the keyboard, or hides it.
    public func toggleTerminal() {
        guard canToggleTerminal, let agent = panelAgent?.id else { return }
        arrange {
            $0.toggle(.terminal(agent), beside: agent, in: paneRoom)
            $0.focus($0.shows(.terminal(agent)) ? .terminal(agent) : .agent(agent))
        }
    }

    /// Closes a pane, and the shell of a terminal with it. Returns false for the last pane, which stays,
    /// unless it's a terminal: its agent takes its place.
    @discardableResult
    public func closePane(_ id: UUID) -> Bool {
        guard let pane = layout.panes.first(where: { $0.id == id }) else { return false }
        if case .terminal(let agent) = pane.content {
            closeTerminal(of: agent)
            return true
        }
        guard layout.panes.count > 1 else { return false }
        arrange { $0.close(id) }
        return true
    }

    /// Ends an agent's shell, whether or not its terminal is showing.
    public func closeTerminal(of agent: AgentID) {
        if layout.shows(.terminal(agent)) { arrange { $0.toggle(.terminal(agent), beside: agent) } }
        onCloseTerminal?(agent)
    }
}
