import SwiftUI
import AppKit
import ParabolicKit

struct RootView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(AppSettings.self) private var settings
    @State private var rename = RenameDraft()

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: selection) { startNewChat(in: $0) }
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            let isSplit = store.layout.panes.count > 1
            ZStack {
                theme[isSplit ? .sidebar : .surface].ignoresSafeArea()
                PaneGrid(node: store.layout.root)
                    .padding(isSplit ? PaneGrid.gap : 0)
            }
            .navigationTitle(store.title(of: store.layout.focused.content))
            .navigationSubtitle(folder?.lastPathComponent ?? "")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let focused {
                        ContextMeter(session: focused)
                        StatusPill(status: focused.status, activity: focused.transcript.activity,
                                   verb: focused.activityVerb(enabled: settings.showsClaudeVerbs))
                    }
                    // Split panes each carry their own.
                    if let focused, !isSplit {
                        ChainChips(agent: focused.id)
                        SendOutputMenu(agent: focused.id)
                        SessionMenu(session: focused)
                        ChangesToggle(agent: focused.id)
                        BrowserToggle(agent: focused.id)
                        RawOutputToggle(pane: store.layout.focused)
                    }
                    if let folder {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                        .help("Show \(folder.lastPathComponent) in Finder")
                    }
                }
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .environment(\.requestRename, RenameRequest { startRename($0) })
        .renameAlert($rename)
        .focusedSceneValue(\.renameAgent, RenameAgentAction { id in if let session = store.session(id) { startRename(session) } })
        .focusedSceneValue(\.newAgent, NewAgentAction { startNewChat(in: nil) })
        .focusedSceneValue(store)
    }

    private var focused: AgentSession? { store.layout.focusedAgent.flatMap(store.session) }

    /// nil for a new chat, whose folder is still being picked.
    private var folder: URL? {
        let content = store.layout.focused.content
        if case .newChat = content { return nil }
        return store.folder(of: content)
    }

    /// The sidebar selects the focused pane's agent; picking one already on screen focuses its pane.
    private var selection: Binding<AgentID?> {
        Binding(get: { store.layout.focusedAgent },
                set: { id in if let id { store.arrange { $0.show(id) } } })
    }

    private func startRename(_ session: AgentSession) {
        rename = RenameDraft(session: session, text: session.record.name)
    }

    private func startNewChat(in folder: URL?) {
        store.arrange { $0.set(.newChat(folder: folder), in: $0.focusedID) }
    }
}
