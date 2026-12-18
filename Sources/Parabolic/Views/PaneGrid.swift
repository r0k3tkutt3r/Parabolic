import SwiftUI
import AppKit
import ParabolicKit

extension EnvironmentValues {
    /// The pane this view sits in is the focused one: its composer holds the keyboard and its
    /// shortcuts are live.
    @Entry var isFocusedPane = true
}

/// Why an agent wants a look: a turn ended out of sight, or it waits on an approval.
enum Attention: Equatable {
    case finished, approval

    init?(_ session: AgentSession) {
        if session.status == .awaitingApproval { self = .approval }
        else if session.hasUnseenResult { self = .finished }
        else { return nil }
    }

    var token: ColorToken {
        switch self {
        case .finished: .accent
        case .approval: .statusAwaiting
        }
    }

    var label: String {
        switch self {
        case .finished: "Finished"
        case .approval: "Needs your approval"
        }
    }
}

extension AgentStore {
    /// A new pane opens as a new chat in the focused agent's project.
    func split(_ axis: PaneLayout.Axis) {
        arrange { $0.split(axis, content: .newChat(folder: folder(of: $0.focused.content))) }
    }

    /// The project folder a pane is about.
    func folder(of content: PaneLayout.Content) -> URL? {
        switch content {
        case .agent(let id), .browser(let id):
            session(id).flatMap { session in workspaces.first { $0.id == session.record.workspaceID }?.folder }
        case .newChat(let folder): folder
        case .diff(let folder): folder
        }
    }

    func title(of content: PaneLayout.Content) -> String {
        switch content {
        case .agent(let id): session(id)?.record.name ?? ""
        case .newChat: "New chat"
        case .diff: "Changes"
        case .browser(let id): session(id).map { "\($0.record.name)’s browser" } ?? "Browser"
        }
    }
}

/// The panes, split as the layout says.
struct PaneGrid: View {
    let node: PaneLayout.Node
    static let gap: CGFloat = 6

    var body: some View {
        switch node {
        case .pane(let pane):
            PaneView(pane: pane)
        case .split(let axis, let children):
            let stack = axis == .row ? AnyLayout(HStackLayout(spacing: Self.gap))
                                     : AnyLayout(VStackLayout(spacing: Self.gap))
            stack {
                ForEach(children) { child in
                    // Zero minimums: panes share the space equally and clip, whatever their content asks for.
                    PaneGrid(node: child)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
            }
        }
    }
}

private struct PaneIdentity: Hashable {
    let pane: UUID
    let content: PaneLayout.Content
}

/// Switches one pane between filtered and raw tool output.
struct RawOutputToggle: View {
    let pane: PaneLayout.Pane
    @Environment(AgentStore.self) private var store

    var body: some View {
        Toggle("Raw Output", systemImage: "curlybraces",
               isOn: Binding(get: { pane.showsRawOutput }, set: { _ in store.arrange { $0.toggleRawOutput(in: pane.id) } }))
            .help(pane.showsRawOutput ? "Filter tool output" : "Show raw tool output")
    }
}

/// Shows or hides the uncommitted changes in an agent's folder, in a pane of its own.
struct ChangesToggle: View {
    let agent: AgentID
    @Environment(AgentStore.self) private var store

    var body: some View {
        let isShown = store.session(agent).map { store.layout.shows(.diff(folder: $0.folder)) } ?? false
        Toggle("Changes", systemImage: "plus.forwardslash.minus",
               isOn: Binding(get: { isShown }, set: { _ in store.toggleChanges(of: agent) }))
            .disabled(!isShown && !store.layout.canSplit)
            .help(isShown ? "Hide this folder's changes" : store.layout.canSplit ? "Show this folder's uncommitted changes"
                : "Close a pane to make room for this folder's changes")
    }
}

/// Shows or hides an agent's browser in a pane of its own.
struct BrowserToggle: View {
    let agent: AgentID
    @Environment(AgentStore.self) private var store

    var body: some View {
        let isShown = store.layout.shows(.browser(agent))
        Toggle("Browser", systemImage: "globe",
               isOn: Binding(get: { isShown }, set: { _ in store.arrange { $0.toggle(.browser(agent), beside: agent) } }))
            .disabled(!isShown && !store.layout.canSplit)
            .help(isShown ? "Hide this agent's browser" : store.layout.canSplit ? "Show this agent's browser"
                : "Close a pane to make room for this agent's browser")
    }
}

private struct PaneView: View {
    let pane: PaneLayout.Pane
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @State private var glows = 0

    private var isSplit: Bool { store.layout.panes.count > 1 }
    private var isFocused: Bool { store.layout.focusedID == pane.id }
    private var session: AgentSession? { pane.agent.flatMap(store.session) }
    /// Shown only off focus: the focused pane is already being looked at.
    private var attention: Attention? { isFocused ? nil : session.flatMap(Attention.init) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isSplit ? 10 : 0, style: .continuous)
        VStack(spacing: 0) {
            if isSplit { PaneHeader(pane: pane, session: session, isFocused: isFocused) }
            content
                // Not the whole pane: switching to raw output keeps the transcript's place and the draft.
                .id(PaneIdentity(pane: pane.id, content: pane.content))
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
        }
        .environment(\.isFocusedPane, isFocused)
        .background(theme[.surface])
        .clipShape(shape)
        // The ring animates on its own: an animation on the whole pane would also animate the
        // transcript's scroll to its last row, which then stops short of the end.
        .overlay { if isSplit { ring(shape) } }
        .background(PaneClickMonitor { store.arrange { $0.focus(pane.id) } })
        .onChange(of: attention) { old, new in
            if new != nil, new != old, !motion.reduced { glows += 1 }
        }
    }

    private func ring(_ shape: RoundedRectangle) -> some View {
        let glowColor = theme[attention?.token ?? .accent]
        return ZStack {
            shape.strokeBorder(ringColor, lineWidth: attention == nil ? 1 : 2)
            shape.stroke(glowColor, lineWidth: 3)
                .shadow(color: glowColor, radius: 14)
                .keyframeAnimator(initialValue: 0.0, trigger: glows) { glow, opacity in
                    glow.opacity(opacity)
                } keyframes: { _ in
                    CubicKeyframe(1, duration: 0.22)
                    CubicKeyframe(1, duration: 0.25)
                    CubicKeyframe(0, duration: 0.9)
                }
        }
        .allowsHitTesting(false)
        .animation(motion.spring, value: attention)
        .animation(motion.spring, value: isFocused)
    }

    private var ringColor: Color {
        if let attention { return theme[attention.token] }
        return isFocused ? theme[.accent].opacity(0.45) : theme[.cardStroke]
    }

    @ViewBuilder private var content: some View {
        switch pane.content {
        case .agent:
            if let session { AgentView(session: session, showsRawOutput: pane.showsRawOutput) } else { theme[.surface] }
        case .newChat(let folder):
            NewChatView(initialFolder: folder) { id in store.arrange { $0.set(.agent(id), in: pane.id) } }
        case .diff(let folder):
            DiffPane(folder: folder)
        case .browser(let agent):
            if let session = store.session(agent) { BrowserPane(session: session) } else { theme[.surface] }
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
    @Environment(\.typography) private var type
    @State private var hovering = false

    private var number: Int? { store.layout.panes.firstIndex { $0.id == pane.id }.map { $0 + 1 } }

    var body: some View {
        // As the pane narrows, chains lose their names, then the state its words: the avatar's badge still shows it.
        ViewThatFits(in: .horizontal) {
            row(showsState: true, showsChainNames: true)
            row(showsState: true, showsChainNames: false)
            row(showsState: false, showsChainNames: false)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(theme[.surface])
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .onHover { hovering = $0 }
    }

    private func row(showsState: Bool, showsChainNames: Bool) -> some View {
        HStack(spacing: 8) {
            if let session {
                AgentAvatar(harness: session.record.harness, status: session.status,
                            attention: isFocused ? nil : Attention(session), size: 18)
                title(session.record.name)
                if showsState {
                    Text(stateLabel(session))
                        .font(type.caption)
                        .foregroundStyle(theme[stateToken(session)])
                        .lineLimit(1)
                }
            } else {
                mark
                title(store.title(of: pane.content))
            }
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if let session {
                    ContextMeter(session: session)
                    ChainChips(agent: session.id, showsNames: showsChainNames)
                    headerIcon(SendOutputMenu(agent: session.id).menuStyle(.button), isOn: false)
                    headerIcon(SessionMenu(session: session).menuStyle(.button), isOn: false)
                    headerToggle(ChangesToggle(agent: session.id), isOn: store.layout.shows(.diff(folder: session.folder)))
                    headerToggle(BrowserToggle(agent: session.id), isOn: store.layout.shows(.browser(session.id)))
                    headerToggle(RawOutputToggle(pane: pane), isOn: pane.showsRawOutput)
                }
                if let number, number <= 9 {
                    Text("⌘\(number)")
                        .font(type.caption.monospacedDigit())
                        .foregroundStyle(theme[.textTertiary])
                        .fixedSize()
                }
                Button {
                    store.arrange { $0.close(pane.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 18, height: 18)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme[.textSecondary])
                .opacity(hovering || isFocused ? 1 : 0.4)
                .help(isFocused ? "Close Pane (⌘W)" : "Close Pane")
                .accessibilityLabel("Close pane")
            }
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(type.secondary.weight(.semibold))
            .foregroundStyle(theme[isFocused ? .textPrimary : .textSecondary])
            .lineLimit(1)
    }

    private func headerToggle(_ toggle: some View, isOn: Bool) -> some View {
        headerIcon(toggle.toggleStyle(.button), isOn: isOn)
    }

    private func headerIcon(_ control: some View, isOn: Bool) -> some View {
        control
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 18, height: 18)
            .contentShape(.rect)
            .foregroundStyle(theme[isOn ? .accent : .textTertiary])
    }

    @ViewBuilder private var mark: some View {
        switch pane.content {
        case .agent, .newChat: BrandMark(size: 14)
        case .diff: IconTile(symbol: "plus.forwardslash.minus", size: 18)
        case .browser: IconTile(symbol: "globe", size: 18)
        }
    }

    private func stateLabel(_ session: AgentSession) -> String {
        if !isFocused, let attention = Attention(session) { return attention.label }
        if session.status == .working, let activity = session.transcript.activity {
            return activity.label(verb: session.activityVerb(enabled: settings.showsClaudeVerbs)) + "…"
        }
        return session.status.label
    }

    private func stateToken(_ session: AgentSession) -> ColorToken {
        if !isFocused, let attention = Attention(session) { return attention.token }
        return session.status == .idle ? .textTertiary : session.status.colorToken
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
