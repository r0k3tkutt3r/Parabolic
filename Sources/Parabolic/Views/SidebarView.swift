import SwiftUI
import AppKit
import ParabolicKit
import ThinkingOrbs

struct SidebarView: View {
    @Environment(AgentStore.self) private var store
    @Binding var selection: AgentID?
    let onNewAgent: (URL?) -> Void
    @State private var pendingRemoval: AgentSession?
    @State private var filter = AgentFilter()
    @Environment(\.theme) private var theme
    @Environment(\.glass) private var glass
    @Environment(\.motion) private var motion
    @Environment(\.chrome) private var chrome
    @Environment(AppSettings.self) private var settings
    @Environment(KeepAwake.self) private var keepAwake
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency

    var body: some View {
        // Stacked, so nothing scrolls under the bars and the column shares one background.
        VStack(spacing: 0) {
            brandBar
            filterBar
            agentList
            footer
        }
        .background { theme[.sidebar].opacity(backgroundStrength).ignoresSafeArea() }
        // Nothing left to filter to, and the toggle that would turn this off is gone.
        .onChange(of: store.agentsNeedingInput) { _, count in
            if count == 0 { filter.needsInputOnly = false }
        }
        .confirmationDialog("Remove \(pendingRemoval?.record.name ?? "agent")?", isPresented: removalBinding,
                            presenting: pendingRemoval) { session in
            Button("Remove \(session.record.name)", role: .destructive) { store.removeAgent(session.id) }
        } message: { session in
            Text(store.removalWarning(for: session.id))
        }
    }

    /// How much of the theme's color covers the system's sidebar material.
    private var backgroundStrength: Double {
        reducesTransparency || contrast == .increased ? GlassStyle.solid.sidebarStrength : glass.sidebarStrength
    }

    private var agentList: some View {
        // Two folders can share a name.
        let names = ProjectLabel.labels(for: store.workspaces.map(\.folder))
        return List(selection: $selection) {
            ForEach(store.workspaces) { workspace in
                let agents = store.agents(in: workspace, matching: filter)
                if !filter.isActive || !agents.isEmpty {
                    Section {
                        ForEach(agents) { session in row(session) }
                    } header: {
                        WorkspaceHeader(name: names[workspace.folder] ?? workspace.name, folder: workspace.folder,
                                        count: agents.count) {
                            onNewAgent(workspace.folder)
                        } onDelete: {
                            store.removeWorkspace(workspace)
                        }
                    }
                }
            }
        }
        .environment(\.sidebarRowSize, rowSize)
        .scrollContentBackground(.hidden)
        .overlay {
            if store.workspaces.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(theme[.textTertiary])
                    Text("Agents appear here, grouped by project folder.")
                        .font(chrome.status)
                        .foregroundStyle(theme[.textSecondary])
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            } else if filter.isActive, store.workspaces.allSatisfy({ store.agents(in: $0, matching: filter).isEmpty }) {
                VStack(spacing: 8) {
                    Text("No agents match.")
                        .font(chrome.status)
                        .foregroundStyle(theme[.textSecondary])
                    Button("Clear Filter") { filter = AgentFilter() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var brandBar: some View {
        HStack(spacing: 8) {
            BrandMark(size: 18)
            Text("Parabolic")
                .font(chrome.groupTitle)
                .foregroundStyle(theme[.textPrimary])
                .lineLimit(1)
            Spacer(minLength: 0)
            Button { onNewAgent(nil) } label: {
                Label("New Agent", systemImage: "square.and.pencil")
                    .font(chrome.status.weight(.medium))
                    .foregroundStyle(theme[.textPrimary])
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(minHeight: Layout.compactHitTarget)
            }
            .buttonStyle(RowButtonStyle(rest: .cardFill, hover: .selection, accentsHover: true))
            .help("New Agent (⌘N)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            needsInputToggle
            UsageSection(readings: store.usage.readings)
                .padding(.horizontal, 10)
            settingsBar
        }
        .overlay(alignment: .top) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    private var settingsBar: some View {
        HStack(spacing: 8) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
                    .font(chrome.status)
                    .foregroundStyle(theme[.textSecondary])
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            }
            .buttonStyle(RowButtonStyle())
            .help("Settings (⌘,)")
            if keepAwake.isHeld {
                Label("Awake", systemImage: "cup.and.saucer.fill")
                    .font(chrome.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .help("Your Mac won't idle to sleep while agents work. Turn this off in Settings > Agents.")
                    .accessibilityLabel("Keeping your Mac awake")
                    .fixedSize()
                    .padding(.trailing, 6)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .animation(motion.spring, value: keepAwake.isHeld)
    }

    @ViewBuilder private var filterBar: some View {
        // A handful of agents can be taken in at a glance.
        if store.sessions.count > 5 || !filter.text.isEmpty {
            TextField("Filter agents", text: $filter.text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Filter agents by name or project")
                .onExitCommand { filter.text = "" }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    /// In the footer: above the list, its arrival would push every row down.
    @ViewBuilder private var needsInputToggle: some View {
        let waiting = store.agentsNeedingInput
        if waiting > 0 {
            Toggle(isOn: $filter.needsInputOnly) {
                Label("Needs input · \(waiting)", systemImage: "hand.raised")
                    .font(chrome.caption.weight(.medium))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Show only agents waiting for you (⌘J goes to the next request)")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
    }

    private func row(_ session: AgentSession) -> some View {
        let isSelected = selection == session.id
        return AgentRow(name: session.record.name, harness: session.record.harness,
                        // No spinner verb: it doesn't say what the agent is doing.
                        state: session.displayState(), request: session.lastRequest,
                        isUnread: session.hasUnreadDot, agent: session.id, tooltip: session.statusTooltip)
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule().fill(theme[.accent]).frame(width: 3).padding(.vertical, 4).offset(x: -7)
                        .accessibilityHidden(true)
                }
            }
            .modifier(ListRowHighlight(isSelected: isSelected,
                                       finishedUnseen: session.displayState() == .finished(isUnseen: true)))
            .tag(session.id)
            .contextMenu {
                SessionControlButtons(session: session)
                Divider()
                Button("Remove Agent", systemImage: "trash", role: .destructive) {
                    pendingRemoval = session
                }
            }
    }

    private var rowSize: SidebarRowSize {
        switch settings.interfaceSize {
        case .small: .small
        case .medium: .medium
        case .large: .large
        }
    }

    private var removalBinding: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }
}

/// Fills a list row while it is selected or the pointer is over it, and sweeps it once when its turn
/// finishes out of sight.
private struct ListRowHighlight: ViewModifier {
    let isSelected: Bool
    let finishedUnseen: Bool
    @State private var sweep = 0
    @AllowedHighlights private var highlights
    // The list insets a row's content from its background, so the row's edges are the background's to watch.
    @State private var isOverContent = false
    @State private var isOverBackground = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onHover { isOverContent = $0 }
            .listRowBackground(
                ZStack {
                    RowHighlight(fill: fill, fades: isSelected && highlights.accents)
                    FinishedSweep(trigger: sweep)
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.rect)
                    .onHover { isOverBackground = $0 }
                    .padding(.horizontal, 10)
            )
            .onChange(of: finishedUnseen) { _, finished in
                if finished, highlights.sweep { sweep += 1 }
            }
    }

    private var fill: ColorToken? {
        if isSelected { .selection } else { isOverContent || isOverBackground ? .cardFill : nil }
    }
}

/// One pass of the finished color from the leading edge to the trailing one, each time `trigger` changes.
private struct FinishedSweep: View {
    let trigger: Int
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { row in
            let width = row.size.width
            LinearGradient(colors: [.clear, theme[.statusFinished].opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: width * 0.6)
                .keyframeAnimator(initialValue: 1.0, trigger: trigger) { band, position in
                    band.offset(x: width * position)
                } keyframes: { _ in
                    MoveKeyframe(-0.6)
                    CubicKeyframe(1.0, duration: 0.8)
                }
        }
        .clipShape(RowButtonStyle.shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceHeader: View {
    let name: String
    let folder: URL
    let count: Int
    let onAdd: () -> Void
    let onDelete: () -> Void
    @State private var confirmsDeletion = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: Layout.iconSpacing) {
            InterfaceSymbol(symbol: "folder")
            Text(name)
                .font(chrome.groupTitle)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(count)")
                .font(chrome.caption)
                .monospacedDigit()
                .foregroundStyle(theme[.textTertiary])
            Spacer(minLength: 0)
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
            }
            .buttonStyle(RowButtonStyle())
            .help("New Agent in \(name)")
            .accessibilityLabel("New Agent in \(name)")
        }
        .foregroundStyle(theme[.textSecondary])
        .contentShape(.rect)
        .help(folder.path(percentEncoded: false))
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
            Button("New Agent Here", systemImage: "plus", action: onAdd)
            Divider()
            Button("Delete Workspace", systemImage: "trash", role: .destructive) {
                confirmsDeletion = true
            }
        }
        .alert("Delete \(name)?", isPresented: $confirmsDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Workspace", role: .destructive, action: onDelete)
        } message: {
            Text("This will also delete all chats in this workspace. The folder and its files will stay on disk.")
        }
    }
}

struct AgentRow: View {
    let name: String
    let harness: HarnessKind
    let state: AgentDisplayState
    let request: String?
    var isUnread = false
    let agent: AgentID
    let tooltip: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(AgentStore.self) private var store

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(harness: harness, state: state, isUnread: isUnread, size: 26, tooltip: tooltip)
            VStack(alignment: .leading, spacing: Layout.metadataSpacing) {
                Text(name)
                    .font(chrome.name)
                    .foregroundStyle(theme[.textPrimary])
                    .lineLimit(1)
                // A waiting state's words are the button that shows the request.
                if state.needsInput {
                    StateText(state: state, agent: agent, tooltip: tooltip)
                } else {
                    Text(state.rowText(request: request))
                        .font(chrome.status)
                        .foregroundStyle(theme[state.colorToken])
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.spokenRow(name: name, request: request, isUnread: isUnread))
        .accessibilityActions {
            if state.needsInput { Button("Show Request") { store.showRequest(of: agent) } }
        }
    }
}
