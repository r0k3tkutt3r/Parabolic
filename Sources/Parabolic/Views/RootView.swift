import SwiftUI
import AppKit
import ParabolicKit

struct RootView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(AppSettings.self) private var settings
    @State private var rename = RenameDraft()
    @State private var startRequest: StartRequest?
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var windowWidth: CGFloat = 0
    @State private var sidebarWidth: CGFloat = 0
    /// The panes are too wide for the side panel to sit beside them. It stays asked for and returns with room.
    @State private var panelYields = false
    @State private var explainsPanel = false

    /// The panes and the side panel together. Measured from outside them, so hiding the panel can't change it.
    private var detailWidth: CGFloat { windowWidth - (columns == .detailOnly ? 0 : sidebarWidth) }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(selection: selection) { startNewChat(in: $0) }
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
        } detail: {
            let isSplit = store.layout.panes.count > 1
            // Window-wide notices go above the panes.
            VStack(spacing: 0) {
                PaneGrid(layout: store.layout)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { store.paneRoom = $0 }
                    .padding(isSplit ? PaneLayout.gap : 0)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            OutsideEditNotice()
                            NotificationPrompt()
                        }
                    }
            }
            // Text that wraps asks for a great height at the least width, which would push the window's
            // content past its edges. So neither the panes nor the panel has a say in the least height.
            .frame(minHeight: 0, maxHeight: .infinity)
            .background { theme[isSplit ? .sidebar : .surface].ignoresSafeArea() }
            // Hiding it to make room isn't the user closing it.
            .inspector(isPresented: Binding(get: { store.shownPanel != nil && !panelYields },
                                            set: { if !$0 && !panelYields { store.show(nil) } })) {
                SidePanelView()
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .inspectorColumnWidth(min: PaneLayout.minSidePanelWidth, ideal: 320, max: 1000)
            }
            .navigationTitle(store.title(of: store.layout.focused.content))
            .navigationSubtitle(store.panelFolder?.lastPathComponent ?? "")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: Layout.iconSpacing) {
                        // Split panes each carry their own.
                        if let focused, !isSplit {
                            StatusPill(state: focused.displayState(verb: focused.activityVerb(enabled: settings.showsClaudeVerbs)),
                                       agent: focused.id)
                            ChainChips(agent: focused.id)
                            EarlierConversationsButton(session: focused)
                        }
                        sidePanelButton
                    }
                    .padding(.horizontal, Layout.rowInset)
                }
            }
        }
        // With the side panel open, still room for a conversation beside it.
        .frame(minWidth: store.shownPanel == nil ? 820 : 960, minHeight: 520)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onChange(of: detailWidth) { fitSidePanel() }
        .onChange(of: store.layout) { fitSidePanel() }
        // Asked for while there's no room, by the button, a menu or a change card: say so.
        .onChange(of: store.shownPanel) { old, new in explainsPanel = old == nil && new != nil && panelYields }
        .environment(\.requestRename, RenameRequest { startRename($0) })
        .renameAlert($rename)
        .environment(\.requestStart, StartRequestAction { startRequest = $0 })
        .sheet(item: $startRequest) { StartSheet(request: $0, store: store, settings: settings) }
        .focusedSceneValue(\.startWhenFinished, StartWhenFinishedAction { startRequest = StartRequest(source: $0) })
        .focusedSceneValue(\.renameAgent, RenameAgentAction { id in if let session = store.session(id) { startRename(session) } })
        .focusedSceneValue(\.newAgent, NewAgentAction { startNewChat(in: nil) })
        .focusedSceneValue(store)
    }

    private var sidePanelButton: some View {
        Button {
            store.show(store.shownPanel == nil ? .tools : nil)
        } label: {
            Image(systemName: "sidebar.trailing")
                .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.shownPanel == nil ? "Show Side Panel" : "Hide Side Panel")
        .help("\(store.shownPanel == nil ? "Show" : "Hide") Side Panel (\(KeyboardShortcut.sidePanel.symbols))")
        .popover(isPresented: $explainsPanel, arrowEdge: .bottom) {
            Text("No room for the side panel beside these panes. It appears when you widen the window or close a pane.")
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(width: 260)
        }
    }

    private func fitSidePanel() {
        guard detailWidth > 0 else { return }
        panelYields = store.layout.hidesSidePanel(detailWidth: detailWidth, isHidden: panelYields)
        if !panelYields { explainsPanel = false }
    }

    private var focused: AgentSession? { store.layout.focusedAgent.flatMap(store.session) }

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
