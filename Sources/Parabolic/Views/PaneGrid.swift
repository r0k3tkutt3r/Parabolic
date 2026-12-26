import SwiftUI
import AppKit
import ParabolicKit

extension EnvironmentValues {
    /// The pane this view sits in is the focused one: its composer holds the keyboard and its
    /// shortcuts are live.
    @Entry var isFocusedPane = true
    /// The height of the pane's content, so what floats over it or sits under it can fit.
    @Entry var paneHeight = CGFloat.infinity
    /// How far a lone pane's page may run on above its top, under the toolbar.
    @Entry var toolbarOverlap: CGFloat = 0
}

/// The coordinate space of a pane's content.
nonisolated let paneSpace = "pane"

extension AgentStore {
    /// Why the focused pane can't be split that way, in words for its menu item; nil if it can.
    func splitRefusal(_ axis: PaneLayout.Axis) -> String? {
        layout.splitRefusal(axis, in: paneRoom).map(words)
    }

    /// A refusal in words for a menu item's title.
    func words(for refusal: PaneLayout.Refusal) -> String {
        switch refusal {
        case .paneLimit: "\(PaneLayout.maxPanes) pane limit"
        case .noRoom: shownPanel == nil ? "no room" : "no room beside the side panel"
        }
    }

    /// A new pane opens as a new chat in the focused agent's project.
    func split(_ axis: PaneLayout.Axis) {
        guard splitRefusal(axis) == nil else { return }
        arrange { $0.split(axis, content: .newChat(folder: folder(of: $0.focused.content))) }
    }

    /// The project folder a pane is about.
    func folder(of content: PaneLayout.Content) -> URL? {
        switch content {
        case .agent(let id), .browser(let id), .terminal(let id):
            session(id).flatMap { session in workspaces.first { $0.id == session.record.workspaceID }?.folder }
        case .newChat(let folder): folder
        case .diff(let folder): folder
        }
    }

    func title(of content: PaneLayout.Content) -> String {
        switch content {
        case .agent(let id): session(id)?.record.name ?? ""
        case .newChat: "New Agent"
        case .diff: "Changes"
        case .browser(let id): session(id).map { "\($0.record.name)’s browser" } ?? "Browser"
        case .terminal(let id): session(id).map { "\($0.record.name)’s terminal" } ?? "Terminal"
        }
    }
}

/// The panes, split as the layout says, rearranged while the window is too small for that. They are one
/// flat list placed by frame, so no rearranging recreates a pane and its message box.
struct PaneGrid: View {
    let layout: PaneLayout
    @Environment(AgentStore.self) private var store
    @Environment(\.motion) private var motion
    /// The divider being dragged, and where to. The sizes are saved when it is let go.
    @GestureState private var drag: (divider: PaneLayout.Divider, position: CGFloat)?

    var body: some View {
        GeometryReader { proxy in
            let shown = dragged(in: proxy.size)
            let arrangement = shown.arrangement(in: proxy.size)
            let toolbarOverlap = shown.panes.count > 1 ? 0 : proxy.safeAreaInsets.top
            ZStack(alignment: .topLeading) {
                PaneFrames(layout: shown) {
                    ForEach(shown.panes) { pane in
                        PaneView(pane: pane, isSplit: shown.panes.count > 1,
                                 size: arrangement.frames[pane.id]?.size ?? proxy.size)
                            .transition(.move(edge: edge(of: pane.id, in: shown)).combined(with: .opacity))
                            .layoutValue(key: PaneKey.self, value: pane.id)
                    }
                }
                // Panes only, as a divider can turn from upright to flat. Keyed on ids, so dragging isn't animated.
                .animation(motion.spring, value: shown.panes.map(\.id))
                ForEach(arrangement.dividers) { divider in
                    handle(divider, in: proxy.size)
                }
            }
            .coordinateSpace(.named(Self.space))
            // A pane leaving by the left edge would otherwise cross the sidebar.
            .clipShape(PaneShape(topOverlap: toolbarOverlap))
            .environment(\.toolbarOverlap, toolbarOverlap)
        }
    }

    private func edge(of pane: UUID, in layout: PaneLayout) -> Edge {
        switch layout.edge(of: pane) {
        case .minXEdge: .leading
        case .minYEdge: .top
        case .maxYEdge: .bottom
        default: .trailing
        }
    }

    private nonisolated static let space = "panes"
    /// Wider than the gap it sits in, so it can be caught.
    private static let hitWidth: CGFloat = 12
    private static let accessibilityStep: CGFloat = 40

    private func dragged(in size: CGSize) -> PaneLayout {
        var shown = layout
        if let drag { shown.move(drag.divider, to: drag.position, in: size) }
        return shown
    }

    private func handle(_ divider: PaneLayout.Divider, in size: CGSize) -> some View {
        let upright = divider.axis == .row
        func along(_ point: CGPoint) -> CGFloat { upright ? point.x : point.y }
        func move(to position: CGFloat) { store.arrange { $0.move(divider, to: position, in: size) } }
        return DividerHandle(upright: upright, isDragged: drag?.divider.id == divider.id)
            .frame(width: upright ? Self.hitWidth : divider.frame.width,
                   height: upright ? divider.frame.height : Self.hitWidth)
            .contentShape(.rect)
            .pointerStyle(upright ? .columnResize : .rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .updating($drag) { value, drag, _ in drag = (divider, along(value.location)) }
                .onEnded { move(to: along($0.location)) })
            .simultaneousGesture(TapGesture(count: 2).onEnded { store.arrange { $0.evenOut(divider) } })
            .accessibilityElement()
            .accessibilityLabel("Divider between \(title(divider.before)) and \(title(divider.after))")
            .accessibilityValue("\(divider.fraction.formatted(.percent.precision(.fractionLength(0)))) for \(title(divider.before))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(to: divider.position + Self.accessibilityStep)
                case .decrement: move(to: divider.position - Self.accessibilityStep)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Make Sizes Equal") { store.arrange { $0.evenOut(divider) } }
            .position(x: divider.frame.midX, y: divider.frame.midY)
    }

    private func title(_ pane: UUID) -> String {
        layout.panes.first { $0.id == pane }.map { store.title(of: $0.content) } ?? "pane"
    }
}

/// A line in the gap while the pointer is on it or dragging it; nothing otherwise, as the panes have borders.
private struct DividerHandle: View {
    let upright: Bool
    let isDragged: Bool
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Capsule()
            .fill(theme[.accent])
            .frame(width: upright ? 2 : nil, height: upright ? nil : 2)
            .padding(upright ? .vertical : .horizontal, 12)
            .opacity(isHovered || isDragged ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

/// A pane's outline, reaching above its top by `topOverlap`.
private nonisolated struct PaneShape: Shape {
    var radius: CGFloat = 0
    let topOverlap: CGFloat

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .path(in: CGRect(x: rect.minX, y: rect.minY - topOverlap, width: rect.width, height: rect.height + topOverlap))
    }
}

private nonisolated struct PaneKey: LayoutValueKey {
    static let defaultValue: UUID? = nil
}

private struct PaneFrames: SwiftUI.Layout {
    let layout: PaneLayout

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        let frames = layout.frames(in: bounds.size)
        for subview in subviews {
            guard let frame = subview[PaneKey.self].flatMap({ frames[$0] }) else { continue }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

private struct PaneIdentity: Hashable {
    let pane: UUID
    let content: PaneLayout.Content
}

private struct PaneView: View {
    let pane: PaneLayout.Pane
    /// Given, not read from the store, so a pane on its way out keeps its header.
    let isSplit: Bool
    /// Where the pane ends up, which its content takes at once.
    let size: CGSize
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @Environment(\.toolbarOverlap) private var toolbarOverlap

    private var isFocused: Bool { store.layout.focusedID == pane.id }
    private var session: AgentSession? { pane.agent.flatMap(store.session) }
    private var isNewChat: Bool { pane.content.isNewChat }
    /// The new chat here is giving way to the agent it just started.
    @State private var startsAgent = false
    @State private var contentHeight = CGFloat.infinity

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isSplit ? 10 : 0, style: .continuous)
        VStack(spacing: 0) {
            if isSplit { PaneHeader(pane: pane, session: session, isFocused: isFocused) }
            // Stacked, so the outgoing and incoming content cross-fade in place.
            ZStack {
                content
                    .clipShape(PaneShape(topOverlap: isNewChat ? toolbarOverlap : 0))
                    // Not the whole pane: switching to raw output keeps the transcript's place and the draft.
                    .id(PaneIdentity(pane: pane.id, content: pane.content))
                    .transition(.opacity)
                    // On its way out, the opening page fades over the agent it started.
                    .zIndex(isNewChat ? 1 : 0)
            }
            .animation(startsAgent ? motion.launch : motion.ease, value: pane.content)
            .onChange(of: pane.content) { startsAgent = false }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .coordinateSpace(.named(paneSpace))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            .environment(\.paneHeight, contentHeight)
        }
        // Final size at once, so text wraps once and a transcript's scroll to its end isn't cut short.
        .frame(width: size.width, height: size.height)
        .transaction(value: store.layout.panes.map(\.id)) { $0.animation = nil }
        // Zero minimums: a pane takes the frame it is given and clips, whatever its content asks for.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        // Under the agent tree a pane takes no keyboard, not even for a message box that appears there.
        .environment(\.isFocusedPane, isFocused && !store.isTreeOpen)
        .background(theme[.surface])
        .clipShape(PaneShape(radius: isSplit ? 10 : 0, topOverlap: toolbarOverlap))
        // The outline means focus and nothing else; what wants attention says so in the header. It
        // animates on its own: an animation on the whole pane would also animate the transcript's
        // scroll to its last row, which then stops short of the end.
        .overlay {
            if isSplit {
                shape.strokeBorder(theme[isFocused ? .accent : .cardStroke], lineWidth: isFocused ? 2 : 1)
                    .allowsHitTesting(false)
                    .animation(motion.spring, value: isFocused)
                    // Fading, a lone pane's old outline would sweep across the text as the pane grows.
                    .transition(.identity)
            }
        }
        // The content holds still inside the pane while the pane moves.
        .geometryGroup()
        // It sees every click in the window, so the tree's would focus the pane under them.
        .background { if !store.isTreeOpen { PaneClickMonitor { store.arrange { $0.focus(pane.id) } } } }
    }

    @ViewBuilder private var content: some View {
        switch pane.content {
        case .agent:
            if let session {
                AgentView(session: session, showsRawOutput: pane.showsRawOutput)
                    .environment(session)
            } else {
                theme[.surface]
            }
        case .newChat(let folder):
            NewChatView(pane: pane.id, initialFolder: folder) { id in
                startsAgent = true
                store.arrange { $0.set(.agent(id), in: pane.id) }
            }
        case .diff(let folder):
            DiffPane(folder: folder)
        case .browser(let agent):
            if let session = store.session(agent) { BrowserPane(session: session) } else { theme[.surface] }
        case .terminal(let agent):
            if let session = store.session(agent) { TerminalPane(session: session) } else { theme[.surface] }
        }
    }
}

/// A split pane's title bar: whose pane it is, its state, its ⌘ number, and a close button.
private struct PaneHeader: View {
    let pane: PaneLayout.Pane
    let session: AgentSession?
    let isFocused: Bool
    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    private var number: Int? {
        store.layout.numbered(in: store.paneRoom).firstIndex { $0.id == pane.id }.map { $0 + 1 }
    }

    var body: some View {
        // As the pane narrows, chains lose their names, then the state its words: the avatar's symbol still shows it.
        ViewThatFits(in: .horizontal) {
            row(showsState: true, showsChainNames: true)
            row(showsState: true, showsChainNames: false)
            row(showsState: false, showsChainNames: false)
        }
        .padding(.horizontal, Layout.rowInset)
        .padding(.vertical, Layout.metadataSpacing)
        .frame(minHeight: 32)
        .background(theme[isFocused ? .selection : .surface])
        .overlay(alignment: .leading) {
            if isFocused {
                Capsule().fill(theme[.accent]).frame(width: 3, height: 16).padding(.leading, 4)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    private func row(showsState: Bool, showsChainNames: Bool) -> some View {
        HStack(spacing: Layout.iconSpacing) {
            if let session {
                let state = session.displayState(verb: session.activityVerb(enabled: settings.showsClaudeVerbs))
                AgentAvatar(harness: session.record.harness, state: state, isUnread: session.hasUnreadDot, size: 18)
                    // A transcript below already animates the same work; one moving indicator is enough.
                    .transformEnvironment(\.motion) { if pane.agent != nil { $0.reduced = true } }
                title(session.record.name)
                if showsState { StateText(state: state, agent: session.id) }
            } else {
                mark
                title(store.title(of: pane.content))
            }
            Spacer(minLength: 4)
            HStack(spacing: Layout.iconSpacing) {
                if let session {
                    ChainChips(agent: session.id, showsNames: showsChainNames)
                    if pane.agent != nil { EarlierConversationsButton(session: session) }
                }
                if let number, number <= 9 {
                    Text("⌘\(number)")
                        .font(chrome.caption.monospacedDigit())
                        .foregroundStyle(theme[.textTertiary])
                        .fixedSize()
                }
                Button {
                    store.closePane(pane.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme[.textSecondary])
                .help(isFocused ? "Close Pane (⌘W)" : "Close Pane")
                .accessibilityLabel("Close pane: \(store.title(of: pane.content))")
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(chrome.name.weight(isFocused ? .semibold : .medium))
            .foregroundStyle(theme[isFocused ? .textPrimary : .textSecondary])
            .lineLimit(1)
            .accessibilityLabel(isFocused ? "\(text), focused pane" : text)
    }

    @ViewBuilder private var mark: some View {
        switch pane.content {
        case .agent, .newChat: BrandMark(size: 14)
        case .diff: InterfaceSymbol(symbol: "plus.forwardslash.minus")
        case .browser: InterfaceSymbol(symbol: "globe")
        case .terminal: InterfaceSymbol(symbol: "terminal")
        }
    }
}

/// Reports a click anywhere in its frame without taking it, so a click into a pane's transcript or
/// composer focuses the pane and still lands where it was aimed. It reports on release: refocusing
/// re-renders the pane, and doing that mid-click would swallow a button's action.
private struct PaneClickMonitor: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.onClick = onClick }

    final class MonitorView: NSView {
        var onClick: (() -> Void)?
        private var monitor: Any?
        /// A left button went down inside; its release reports the click wherever it lands.
        private var pressed = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.received(event) }
                return event
            }
        }

        private func received(_ event: NSEvent) {
            guard event.window === window else { return }
            let inside = bounds.contains(convert(event.locationInWindow, from: nil))
            switch event.type {
            case .leftMouseDown: pressed = inside
            case .leftMouseUp:
                guard pressed else { return }
                pressed = false
                DispatchQueue.main.async { [weak self] in self?.onClick?() }
            default: if inside { onClick?() }
            }
        }
    }
}
