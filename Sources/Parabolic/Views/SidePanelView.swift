import AppKit
import ParabolicKit
import SwiftUI

extension KeyboardShortcut {
    static let sidePanel = KeyboardShortcut("0", modifiers: [.command, .option])
    static let changes = KeyboardShortcut("g", modifiers: [.command, .shift])
    static let browser = KeyboardShortcut("b", modifiers: [.command, .shift])
    static let terminal = KeyboardShortcut("`", modifiers: .control)
    static let rawOutput = KeyboardShortcut("r", modifiers: [.command, .shift])

    /// As menus write it: ⇧⌘B.
    var symbols: String {
        let held: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return held.filter { modifiers.contains($0.0) }.map(\.1).joined() + String(key.character).uppercased()
    }
}

/// The window's right-hand panel: a list of everything it offers by name, or the tool picked from it.
struct SidePanelView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            switch store.shownPanel {
            case .changes:
                if let folder = store.panelFolder {
                    PanelHeader(title: "Changes")
                    DiffPane(folder: folder).id(folder)
                }
            case .browser:
                if let session = store.panelAgent {
                    PanelHeader(title: "Browser")
                    BrowserPane(session: session).id(session.id)
                }
            case .tools, nil:
                ToolList()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme[.surface])
    }
}

/// Names the open tool and leads back to the list.
private struct PanelHeader: View {
    let title: String
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        PaneBar {
            Button { store.show(.tools) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").imageScale(.small)
                    Text(title).fontWeight(.semibold).foregroundStyle(theme[.textPrimary])
                }
                .frame(height: 24)
                .contentShape(.rect)
            }
            .help("Back to all tools")
            .accessibilityLabel("Back to all tools")
            Spacer(minLength: 0)
        }
    }
}

private struct ToolList: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.requestRename) private var requestRename

    var body: some View {
        let pane = store.layout.focused
        let agent = pane.agent.flatMap(store.session)
        ViewThatFits(in: .vertical) {
            rows(pane: pane, agent: agent)
            ScrollView { rows(pane: pane, agent: agent) }
        }
        .buttonStyle(ToolRowStyle())
    }

    private func rows(pane: PaneLayout.Pane, agent: AgentSession?) -> some View {
        VStack(spacing: 2) {
            Button { store.show(.changes) } label: {
                ToolRow(title: "Changes", symbol: "plus.forwardslash.minus", shortcut: .changes)
            }
            .disabled(!store.offers(.changes))
            Button { store.show(.browser) } label: {
                ToolRow(title: "Browser", symbol: "globe", shortcut: .browser)
            }
            .disabled(!store.offers(.browser))
            Button { store.toggleTerminal() } label: {
                ToolRow(title: store.showsTerminal ? "Hide Terminal" : "Terminal", symbol: "terminal", shortcut: .terminal)
            }
            .disabled(!store.canToggleTerminal)
            Button { if let folder = store.panelFolder { NSWorkspace.shared.activateFileViewerSelecting([folder]) } } label: {
                ToolRow(title: "Show in Finder", symbol: "folder")
            }
            .disabled(store.panelFolder == nil)

            Divider().padding(.horizontal, 10).padding(.vertical, 8)

            Button { store.arrange { $0.toggleRawOutput(in: pane.id) } } label: {
                ToolRow(title: pane.showsRawOutput ? "Filter Tool Output" : "Show Raw Tool Output",
                        symbol: "curlybraces", shortcut: .rawOutput)
            }
            .disabled(agent == nil)
            Menu {
                if let agent { ChainTargets(agent: agent.id, store: store) }
            } label: {
                ToolRow(title: "Send Output To", symbol: "arrowshape.turn.up.right", opensMenu: true)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .disabled(agent == nil || store.sessions.count < 2)
            .help(store.sessions.count < 2 ? "Add another agent to send this one's output to" : "Send this agent's output to another agent")
            Button { if let agent { requestRename(agent) } } label: {
                ToolRow(title: "Rename Agent…", symbol: "pencil")
            }
            .disabled(agent == nil)
            Button { if let agent { store.forkAndOpen(agent.id) } } label: {
                ToolRow(title: "Fork Agent", symbol: "arrow.triangle.branch")
            }
            .disabled(agent?.status.isMidTurn ?? true)
        }
        .frame(maxWidth: 300)
        .padding(16)
        .frame(maxWidth: .infinity)
    }
}

private struct ToolRow: View {
    let title: String
    let symbol: String
    var shortcut: KeyboardShortcut?
    var opensMenu = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            if let shortcut {
                Text(shortcut.symbols)
                    .font(type.secondary)
                    .foregroundStyle(theme[.textTertiary])
                    .accessibilityHidden(true)
            }
            if opensMenu {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(theme[.textTertiary])
                    .accessibilityHidden(true)
            }
        }
        .font(type.body)
        .foregroundStyle(theme[.textPrimary])
        .padding(.horizontal, 10)
        .frame(minHeight: 34)
    }
}

private struct ToolRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.theme) private var theme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            configuration.label
                .background(hovering && isEnabled ? theme[.cardFill] : .clear, in: shape)
                .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .contentShape(shape)
                .onHover { hovering = $0 }
        }
    }
}
