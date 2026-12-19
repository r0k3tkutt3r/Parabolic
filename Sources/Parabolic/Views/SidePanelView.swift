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
        if let subject {
            ViewThatFits(in: .vertical) {
                content(subject)
                ScrollView { content(subject) }
            }
            .buttonStyle(ToolRowStyle())
        } else {
            NoProject(choose: chooseFolder)
        }
    }

    /// The agent in focus, else the project of the focused pane. nil in a chat with neither.
    private var subject: PanelSubject? {
        if let agent = store.panelAgent {
            return .agent(name: agent.record.name, harness: agent.record.harness, status: agent.status,
                          folder: agent.folder)
        }
        return store.panelFolder.map(PanelSubject.project)
    }

    private func content(_ subject: PanelSubject) -> some View {
        let pane = store.layout.focused
        let agent = pane.agent.flatMap(store.session)
        return VStack(alignment: .leading, spacing: 0) {
            SubjectHeader(subject: subject)
            ToolGroup(title: "Workspace", reason: store.sharedReason(in: .workspace)) {
                row(.changes) {
                    Button { store.show(.changes) } label: {
                        ToolRow(title: "Changes", symbol: "plus.forwardslash.minus", shortcut: .changes)
                    }
                }
                row(.browser) {
                    Button { store.show(.browser) } label: {
                        ToolRow(title: "Browser", symbol: "globe", shortcut: .browser)
                    }
                }
                row(.showInFinder) {
                    Button { if let folder = store.panelFolder { NSWorkspace.shared.activateFileViewerSelecting([folder]) } } label: {
                        ToolRow(title: "Show in Finder", symbol: "folder")
                    }
                }
            }
            ToolGroup(title: "Agent", reason: store.sharedReason(in: .agent)) {
                row(.rawOutput) {
                    Button { store.arrange { $0.toggleRawOutput(in: pane.id) } } label: {
                        ToolRow(title: pane.showsRawOutput ? "Filter Tool Output" : "Show Raw Tool Output",
                                symbol: "curlybraces", shortcut: .rawOutput)
                    }
                }
                row(.sendOutput) {
                    Menu {
                        if let agent { ChainTargets(agent: agent.id, store: store) }
                    } label: {
                        ToolRow(title: "Send Output To", symbol: "arrowshape.turn.up.right", opensMenu: true)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                }
                row(.rename) {
                    Button { if let agent { requestRename(agent) } } label: {
                        ToolRow(title: "Rename Agent…", symbol: "pencil")
                    }
                }
                row(.fork) {
                    Button { if let agent { store.forkAndOpen(agent.id) } } label: {
                        ToolRow(title: "Fork Agent", symbol: "arrow.triangle.branch")
                    }
                }
            }
            .padding(.top, 16)
        }
        .frame(maxWidth: 340, alignment: .leading)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ action: PanelAction, @ViewBuilder _ content: () -> some View) -> some View {
        ActionRow(availability: store.availability(of: action),
                  sharesReason: store.sharedReason(in: action.group) != nil, content: content)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder this chat works in."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.arrange { $0.set(.newChat(folder: url), in: $0.focusedID) }
    }
}

/// What the panel is about: the agent in focus, or a project with no agent.
private enum PanelSubject {
    case agent(name: String, harness: HarnessKind, status: AgentStatus, folder: URL)
    case project(URL)
}

private struct SubjectHeader: View {
    let subject: PanelSubject
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 10) {
            switch subject {
            case .agent(_, let harness, let status, _): AgentAvatar(harness: harness, status: status, size: 32)
            case .project: IconTile(symbol: "folder", size: 32)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(chrome.name).foregroundStyle(theme[.textPrimary])
                Text(detail).font(chrome.status).foregroundStyle(theme[.textSecondary])
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .accessibilityElement(children: .combine)
    }

    private var folder: URL {
        switch subject {
        case .agent(_, _, _, let folder), .project(let folder): folder
        }
    }

    private var title: String {
        if case .agent(let name, _, _, _) = subject { name } else { folder.lastPathComponent }
    }

    /// An agent shows its project's name; a project, where it is.
    private var detail: String {
        if case .agent = subject { folder.lastPathComponent }
        else { (folder.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }
    }
}

/// A heading over rows. Where every row lacks the same thing, one caption says so under the last.
private struct ToolGroup<Rows: View>: View {
    let title: String
    let reason: String?
    @ViewBuilder let rows: Rows
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(chrome.caption.weight(.semibold))
                .foregroundStyle(theme[.textSecondary])
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            rows
            if let reason { Reason(text: reason) }
        }
    }
}

/// One tool. While it can't be used, its caption says why, and so do its hint and tooltip.
private struct ActionRow<Content: View>: View {
    let availability: PanelAction.Availability
    /// The group's caption already gives the reason.
    let sharesReason: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
                .disabled(!availability.isAvailable)
                .help(availability.reason ?? "")
                .accessibilityHint(availability.reason ?? "")
            if let reason = availability.reason, !sharesReason { Reason(text: reason) }
        }
    }
}

private struct Reason: View {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(text)
            .font(chrome.caption)
            .foregroundStyle(theme[.textSecondary])
            .fixedSize(horizontal: false, vertical: true)
            // Under the title, past the symbol column.
            .padding(.leading, 40)
            .padding(.trailing, 10)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The row's hint already says it.
            .accessibilityHidden(true)
    }
}

/// A project-less chat has nothing to show tools for yet.
private struct NoProject: View {
    let choose: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(theme[.textSecondary])
                .accessibilityHidden(true)
            Text("No project yet").font(chrome.groupTitle).foregroundStyle(theme[.textPrimary])
            Text("Choose a folder to see its changes and use the browser and agent tools.")
                .font(chrome.status)
                .foregroundStyle(theme[.textSecondary])
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose Folder…", action: choose)
                .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: 300)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ToolRow: View {
    let title: String
    let symbol: String
    var shortcut: KeyboardShortcut?
    var opensMenu = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title).font(chrome.name).lineLimit(1)
            Spacer(minLength: 8)
            // One trailing column, so shortcuts and the menu arrow share a right edge.
            Group {
                if let shortcut {
                    Text(shortcut.symbols).font(chrome.caption)
                } else if opensMenu {
                    Image(systemName: "chevron.right").imageScale(.small)
                }
            }
            .foregroundStyle(theme[.textSecondary])
            .frame(minWidth: 36, alignment: .trailing)
            .accessibilityHidden(true)
        }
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

private struct PreviewPanel: View {
    let subject: PanelSubject
    let workspace: [PanelAction.Availability]
    let agent: [PanelAction.Availability]
    var shares: (workspace: String?, agent: String?) = (nil, nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SubjectHeader(subject: subject)
            ToolGroup(title: "Workspace", reason: shares.workspace) {
                ActionRow(availability: workspace[0], sharesReason: shares.workspace != nil) {
                    Button {} label: { ToolRow(title: "Changes", symbol: "plus.forwardslash.minus", shortcut: .changes) }
                }
                ActionRow(availability: workspace[1], sharesReason: shares.workspace != nil) {
                    Button {} label: { ToolRow(title: "Browser", symbol: "globe", shortcut: .browser) }
                }
            }
            ToolGroup(title: "Agent", reason: shares.agent) {
                ActionRow(availability: agent[0], sharesReason: shares.agent != nil) {
                    Button {} label: { ToolRow(title: "Show Raw Tool Output", symbol: "curlybraces", shortcut: .rawOutput) }
                }
                ActionRow(availability: agent[1], sharesReason: shares.agent != nil) {
                    Button {} label: { ToolRow(title: "Send Output To", symbol: "arrowshape.turn.up.right", opensMenu: true) }
                }
                ActionRow(availability: agent[2], sharesReason: shares.agent != nil) {
                    Button {} label: { ToolRow(title: "Fork Agent", symbol: "arrow.triangle.branch") }
                }
            }
            .padding(.top, 16)
        }
        .buttonStyle(ToolRowStyle())
        .padding(16)
    }
}

#Preview("Working agent, one agent") {
    PreviewPanel(
        subject: .agent(name: "Refactor parser", harness: .claude, status: .working, folder: URL(filePath: "/Users/me/Parabolic")),
        workspace: [.available, .available],
        agent: [.available, .unavailable("Add another agent to send this one's output to."),
                .unavailable("Wait for the agent to finish its turn.")])
        .frame(width: 280)
        .background(.background)
}

#Preview("Project, no agent") {
    PreviewPanel(
        subject: .project(URL(filePath: "/Users/me/Coding/Parabolic")),
        workspace: [.available, .unavailable("Start the chat to open its browser.")],
        agent: Array(repeating: .unavailable("Open an agent first."), count: 3),
        shares: (nil, "Open an agent first."))
        .frame(width: 320)
        .background(.background)
}

#Preview("No project") {
    NoProject {}
        .frame(width: 280, height: 360)
        .background(.background)
}
