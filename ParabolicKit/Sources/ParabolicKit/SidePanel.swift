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

    /// nil for a new chat, whose folder is still being picked.
    public var panelFolder: URL? {
        if case .diff(let folder) = layout.focused.content { folder } else { panelAgent?.folder }
    }

    public func offers(_ panel: SidePanel) -> Bool {
        switch panel {
        case .tools: true
        case .changes: panelFolder != nil
        case .browser: panelAgent != nil
        }
    }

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
