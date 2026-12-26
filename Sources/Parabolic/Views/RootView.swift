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
    @State private var treeMoved = Date.distantPast

    /// The panes and the side panel together. Measured from outside them, so hiding the panel can't change it.
    private var detailWidth: CGFloat {
        // As the window narrows, the sidebar's own width arrives a moment late, and the toolbar can miss
        // the second of two changes.
        windowWidth - (columns == .detailOnly ? 0 : min(sidebarWidth, maxSidebarWidth))
    }
    private var maxSidebarWidth: CGFloat { HeaderFit.maxSidebarWidth(windowWidth: windowWidth) }

    private var toolbarRoom: CGFloat {
        HeaderFit.toolbarRoom(detailWidth: detailWidth, hidesSidebar: columns == .detailOnly)
    }
    private let sidePanelButtonWidth = Layout.compactHitTarget + Layout.rowInset

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(selection: selection) { startNewChat(in: $0) }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
                // Last: the split view doesn't see the limits from inside another modifier.
                .navigationSplitViewColumnWidth(min: HeaderFit.minSidebarWidth, ideal: 260, max: maxSidebarWidth)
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
            .modifier(AgentTreeCover())
            .background { theme[isSplit ? .sidebar : .surface].ignoresSafeArea() }
            // The toolbar's own grey would sit beside the pane's color. A lone pane shows through instead: a new
            // chat's art runs on under it.
            .toolbarBackground(theme[isSplit ? .sidebar : .surface], for: .windowToolbar)
            .toolbarBackgroundVisibility(isSplit && !store.isTreeOpen ? .visible : .hidden, for: .windowToolbar)
            .inspector(isPresented: Binding(get: { store.shownPanel != nil && !panelYields && !store.isTreeOpen },
                                            set: sidePanelMoved)) {
                SidePanelView()
                    .frame(minHeight: 0, maxHeight: .infinity)
                    .inspectorColumnWidth(min: PaneLayout.minSidePanelWidth, ideal: 320, max: 1000)
            }
            .navigationTitle(store.isTreeOpen ? "Agent Tree" : store.title(of: store.layout.focused.content))
            .navigationSubtitle(store.isTreeOpen ? "" : store.panelFolder?.lastPathComponent ?? "")
            .toolbar {
                // Under the tree there is no pane for them to act on.
                if !store.isTreeOpen {
                    // Split panes each carry their own.
                    let controlled = isSplit ? nil : focused
                    if let focused = controlled {
                        ToolbarItem(placement: .primaryAction) {
                            AgentToolbarControls(session: focused, room: max(0, toolbarRoom - sidePanelButtonWidth))
                        }
                    }
                    // An item of its own, so nothing beside it can take it along when the toolbar runs out of room.
                    ToolbarItem(placement: .primaryAction) {
                        sidePanelButton
                            .padding(.leading, controlled == nil ? Layout.rowInset : 0)
                            .padding(.trailing, Layout.rowInset)
                    }
                }
            }
        }
        // With the side panel open, still room for a conversation beside it.
        .frame(minWidth: store.shownPanel == nil ? 820 : 960, minHeight: 520)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onChange(of: detailWidth) { fitSidePanel() }
        .onChange(of: store.layout) { fitSidePanel() }
        .onChange(of: store.isTreeOpen) { treeMoved = .now }
        // Asked for while there's no room, by the button, a menu or a change card: say so.
        .onChange(of: store.shownPanel) { old, new in explainsPanel = old == nil && new != nil && panelYields }
        .environment(\.requestRename, RenameRequest { startRename($0) })
        .renameAlert($rename)
        // Here rather than in the sidebar, which can be hidden when the menu asks.
        .confirmationDialog("Remove \(pendingRemoval?.record.name ?? "agent")?",
                            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { store.pendingRemoval = nil } }),
                            presenting: pendingRemoval) { session in
            Button("Remove \(session.record.name)", role: .destructive) { store.removeAgent(session.id) }
        } message: { session in
            Text(store.removalWarning(for: session.id))
        }
        .environment(\.requestStart, StartRequestAction { startRequest = $0 })
        .sheet(item: $startRequest) { StartSheet(request: $0, store: store, settings: settings) }
        .focusedSceneValue(\.startWhenFinished, StartWhenFinishedAction { startRequest = StartRequest(source: $0) })
        .focusedSceneValue(\.renameAgent, RenameAgentAction { id in if let session = store.session(id) { startRename(session) } })
        .focusedSceneValue(\.newAgent, NewAgentAction { startNewChat(in: nil) })
        .focusedSceneValue(store)
    }

    private var sidePanelButton: some View {
        Button {
            store.toggleSidePanel()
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

    /// Dragging the window's right edge opens and closes the panel too, and SwiftUI repeats each change made here.
    private func sidePanelMoved(isPresented: Bool) {
        // Already on screen, and the window widens for it when it can.
        if isPresented, !store.isTreeOpen { panelYields = false }
        // The column says it has hidden only once it's out of sight, which can be after a quick look at the tree.
        store.sidePanelColumnMoved(isPresented: isPresented, yields: panelYields || treeMoved.timeIntervalSinceNow > -1)
    }

    private func fitSidePanel() {
        guard detailWidth > 0 else { return }
        panelYields = store.layout.hidesSidePanel(detailWidth: detailWidth, isHidden: panelYields)
        if !panelYields { explainsPanel = false }
    }

    private var focused: AgentSession? { store.layout.focusedAgent.flatMap(store.session) }

    private var pendingRemoval: AgentSession? { store.pendingRemoval.flatMap(store.session) }

    /// The sidebar selects the focused pane's agent; picking one already on screen focuses its pane.
    private var selection: Binding<AgentID?> {
        // Under the tree no row is selected, so picking any is a change, the focused agent's included.
        Binding(get: { store.isTreeOpen ? nil : store.layout.focusedAgent },
                set: { id in if let id { store.pick(id) } })
    }

    private func startRename(_ session: AgentSession) {
        rename = RenameDraft(session: session, text: session.record.name)
    }

    private func startNewChat(in folder: URL?) {
        store.arrange { $0.set(.newChat(folder: folder), in: $0.focusedID) }
        store.closeTree()
    }
}

/// Lays the agent tree over the panes, which stay alive and laid out underneath, out of reach.
private struct AgentTreeCover: ViewModifier {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @State private var window: NSWindow?
    /// What had the keyboard when the tree opened, and the pane that was focused then.
    @State private var held: (responder: NSResponder, pane: PaneLayout.Pane)?

    func body(content: Content) -> some View {
        let isOpen = store.isTreeOpen
        content
            .animation(motion.spring) { $0.opacity(isOpen ? 0 : 1) }
            .allowsHitTesting(!isOpen)
            .disabled(isOpen)
            .accessibilityHidden(isOpen)
            .overlay {
                ZStack {
                    if isOpen {
                        theme[.surface].ignoresSafeArea()
                            .transition(.opacity)
                        AgentTreeView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            // It comes forward out of the panes rather than sliding over them.
                            .transition(.scale(scale: 0.97).combined(with: .opacity))
                            .zIndex(1)
                    }
                }
                .animation(motion.spring, value: isOpen)
            }
            // Escape closes it wherever the keyboard is.
            .background {
                if isOpen {
                    Button("Close Agent Tree") { store.closeTree() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
            // A turn later: the window arrives in the middle of a view update.
            .background(WindowReader { found in Task { @MainActor in window = found } })
            .onChange(of: isOpen) { if isOpen { takeKeyboard() } else { giveKeyboardBack() } }
    }

    private func takeKeyboard() {
        guard let window, var responder = window.firstResponder, responder !== window else { return }
        // A text field types in a shared editor, and only the field itself can be given the keyboard back.
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            responder = field
        }
        held = (responder, store.layout.focused)
        window.makeFirstResponder(nil)
    }

    private func giveKeyboardBack() {
        guard let (responder, pane) = held else { return }
        held = nil
        // A pane that wasn't focused before takes the keyboard by itself.
        guard store.layout.focused == pane else { return }
        // Once the panes have updated, so this has the last word.
        Task { @MainActor in
            guard (responder as? NSView)?.window === window else { return }
            window?.makeFirstResponder(responder)
        }
    }
}

/// The focused agent's state, chains and earlier conversations in the toolbar, never wider than `room`.
/// They share a capsule with the side panel button after them.
private struct AgentToolbarControls: View {
    let session: AgentSession
    let room: CGFloat
    @State private var widths: [HeaderFit: CGFloat] = [:]
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let rest = Layout.rowInset + Layout.iconSpacing + Layout.compactHitTarget + Layout.iconSpacing
        AtMost(width: room) {
            HStack(spacing: Layout.iconSpacing) {
                status(.most(in: room - rest, widths: widths))
                EarlierConversationsButton(session: session)
            }
            .padding(.leading, Layout.rowInset)
            .padding(.trailing, Layout.iconSpacing)
        }
        .clipped()
        .background {
            ZStack {
                ForEach(HeaderFit.allCases, id: \.self) { fit in
                    status(fit)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths[fit] = $0 }
                }
            }
            .environment(\.motion, Motion(reduced: true))
            .hidden()
        }
        .background(ToolbarItemResizer())
    }

    private func status(_ fit: HeaderFit) -> some View {
        HStack(spacing: Layout.iconSpacing) {
            StatusPill(state: session.displayState(verb: session.activityVerb(enabled: settings.showsClaudeVerbs)),
                       agent: session.id, showsLabel: fit != .symbols)
            ChainChips(agent: session.id, showsNames: fit == .whole)
                .fixedSize()
        }
    }
}

/// Keeps its content within a width, and has that one size whatever it is offered: a toolbar drops an
/// item too wide for it, and leaves one that could be narrower at its old width when there's more room.
private nonisolated struct AtMost: SwiftUI.Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: min(size.width, width), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Has the toolbar measure its item again whenever the item's width changes. It misses a change made
/// while the window resizes, and the item would then cover the one after it.
private struct ToolbarItemResizer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ResizerView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class ResizerView: NSView {
        override func setFrameSize(_ size: NSSize) {
            let changes = size.width != frame.width
            super.setFrameSize(size)
            guard changes else { return }
            // Once this layout is over; during it, the toolbar takes no notice.
            DispatchQueue.main.async { [weak self] in
                var view: NSView? = self
                while let current = view {
                    current.invalidateIntrinsicContentSize()
                    view = current.superview
                }
            }
        }
    }
}
