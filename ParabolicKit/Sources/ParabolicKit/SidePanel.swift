import Foundation

/// What the window's right-hand panel shows. It follows the focused pane.
public enum SidePanel: String, Codable, Sendable {
    /// The list of everything the panel and the focused agent offer.
    case tools
    /// The uncommitted git changes in the focused pane's folder.
    case changes
    /// The focused agent's browser.
    case browser
}

extension AgentStore {
    /// The agent the panel is about: the focused one, or the one whose browser or terminal is focused.
    public var panelAgent: AgentSession? { layout.focused.content.agent.flatMap(session) }

    /// nil for a new chat whose folder is still to be picked.
    public var panelFolder: URL? {
        switch layout.focused.content {
        case .diff(let folder): folder
        case .newChat(let folder): folder
        case .agent, .browser, .terminal: panelAgent?.folder
        }
    }

    public func offers(_ panel: SidePanel) -> Bool {
        switch panel {
        case .tools: true
        case .changes: availability(of: .changes).isAvailable
        case .browser: availability(of: .browser).isAvailable
        }
    }

    /// Whether the panel and the menus can offer an action now, and if not, what's missing.
    public func availability(of action: PanelAction) -> PanelAction.Availability {
        switch action {
        case .changes:
            panelFolder == nil ? .unavailable("Choose a project folder first.") : .available
        case .browser:
            panelAgent == nil ? .unavailable("Start the chat to open its browser.") : .available
        case .terminal:
            if panelAgent == nil { .unavailable("Start the chat to open its terminal.") }
            else if let refusal = terminalRefusal {
                .unavailable(refusal == .paneLimit ? "Close a pane to make room for the terminal."
                             : "Make the window bigger or close a pane to make room for the terminal.")
            }
            else { .available }
        case .showInFinder:
            panelFolder == nil ? .unavailable("Choose a project folder first.") : .available
        case .rawOutput, .rename, .startWhenFinished:
            focusedSession == nil ? .unavailable("Open an agent first.") : .available
        case .sendOutput:
            if focusedSession == nil { .unavailable("Open an agent first.") }
            else if sessions.count < 2 { .unavailable("Add another agent to send this one's output to.") }
            else { .available }
        case .fork:
            if let focusedSession {
                focusedSession.status.isMidTurn ? .unavailable("Wait for the agent to finish its turn.") : .available
            } else {
                .unavailable("Open an agent first.")
            }
        }
    }

    /// The one reason a whole group is unavailable, when every action in it lacks the same thing.
    public func sharedReason(in group: PanelAction.Group) -> String? {
        let reasons = PanelAction.allCases.filter { $0.group == group }.map { availability(of: $0).reason }
        guard let first = reasons.first, first != nil, reasons.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private var focusedSession: AgentSession? { layout.focusedAgent.flatMap(session) }

    /// What the open panel has to show for the focused pane: the list, when the chosen tool has nothing.
    /// nil while the panel is closed.
    public var shownPanel: SidePanel? {
        guard let panel else { return nil }
        // A web view can only be in one place, and a layout saved before the panel can have it in a pane.
        if panel == .browser, let panelAgent, layout.shows(.browser(panelAgent.id)) { return .tools }
        return offers(panel) ? panel : .tools
    }

    /// Opens the panel on a tool, or closes it if it already shows that.
    public func togglePanel(_ panel: SidePanel) { show(shownPanel == panel ? nil : panel) }

    /// nil closes the panel.
    public func show(_ panel: SidePanel?) {
        if panel == .browser, let agent = panelAgent?.id, layout.shows(.browser(agent)) {
            arrange { $0.toggle(.browser(agent), beside: agent) }
        }
        self.panel = panel
    }
}

/// Something the side panel and the menu bar offer, whose availability is the same in both.
public enum PanelAction: CaseIterable, Sendable {
    case changes, browser, terminal, showInFinder
    case rawOutput, sendOutput, startWhenFinished, rename, fork

    public enum Group: Sendable {
        /// About the project the focused pane is in.
        case workspace
        /// About the focused agent.
        case agent
    }

    public var group: Group {
        switch self {
        case .changes, .browser, .terminal, .showInFinder: .workspace
        case .rawOutput, .sendOutput, .startWhenFinished, .rename, .fork: .agent
        }
    }

    public enum Availability: Equatable, Sendable {
        case available
        /// Names the missing prerequisite, in words fit for a caption or an accessibility hint.
        case unavailable(String)

        public var isAvailable: Bool { self == .available }

        public var reason: String? {
            if case .unavailable(let reason) = self { reason } else { nil }
        }
    }
}
