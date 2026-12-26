import Foundation

/// What the window's right-hand panel shows. It follows the focused pane.
public enum SidePanel: String, Codable, Sendable {
    /// The uncommitted git changes in the focused pane's folder.
    case changes
    /// The focused agent's browser.
    case browser

    /// Older builds saved a list of commands as "tools".
    public init(from decoder: any Decoder) throws {
        self = SidePanel(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .changes
    }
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

    private var focusedSession: AgentSession? { layout.focusedAgent.flatMap(session) }

    /// What the open panel shows for the focused pane: Changes, when the chosen view has nothing or is
    /// in a pane. nil while the panel is closed.
    public var shownPanel: SidePanel? {
        guard let panel else { return nil }
        // A web view can only be in one place, and a layout saved before the panel can have it in a pane.
        if panel == .browser, let panelAgent, layout.shows(.browser(panelAgent.id)) { return .changes }
        return offers(panel) ? panel : .changes
    }

    /// Opens the panel on the view used last, or closes it. Opening moves no pane.
    public func toggleSidePanel() { panel = panel == nil ? lastPanel : nil }

    /// Opens the panel on a view, or closes it if it already shows that.
    public func togglePanel(_ panel: SidePanel) { show(shownPanel == panel ? nil : panel) }

    /// The panel's column came or went on screen. `yields` is the window hiding it to make room.
    public func sidePanelColumnMoved(isPresented: Bool, yields: Bool) {
        // The tree hides the column too, and neither that nor yielding is the user closing the panel.
        guard !isTreeOpen else { return }
        if isPresented {
            if shownPanel == nil { toggleSidePanel() }
        } else if !yields {
            show(nil)
        }
    }

    /// nil closes the panel.
    public func show(_ panel: SidePanel?) {
        if panel == .browser, let agent = panelAgent?.id, layout.shows(.browser(agent)) {
            arrange { $0.toggle(.browser(agent), beside: agent) }
        }
        self.panel = panel
    }
}

/// Something the menus and the side panel offer, whose availability is the same in both.
public enum PanelAction: CaseIterable, Sendable {
    case changes, browser, terminal, showInFinder
    case rawOutput, sendOutput, startWhenFinished, rename, fork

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
