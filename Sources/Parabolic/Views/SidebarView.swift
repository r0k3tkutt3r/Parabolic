import SwiftUI
import AppKit
import ParabolicKit
import ThinkingOrbs

struct SidebarView: View {
    @Environment(AgentStore.self) private var store
    @Binding var selection: AgentID?
    let onNewAgent: (URL?) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.glass) private var glass
    @Environment(\.motion) private var motion
    @Environment(\.chrome) private var chrome
    @Environment(AppSettings.self) private var settings
    @Environment(KeepAwake.self) private var keepAwake
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @FocusState private var isFiltering: Bool

    private var filter: AgentFilter { store.sidebarFilter }

    var body: some View {
        // Stacked, so nothing scrolls under the bars and the column shares one background.
        VStack(spacing: 0) {
            brandBar
            AgentTreeButton()
            filterBar
            sortBar
            agentList
            footer
        }
        .background { theme[.sidebar].opacity(backgroundStrength).ignoresSafeArea() }
        // Nothing left to filter to, and the toggle that would turn this off is gone.
        .onChange(of: store.agentsNeedingInput) { _, count in
            if count == 0 { store.sidebarFilter.needsInputOnly = false }
        }
    }

    /// How much of the theme's color covers the system's sidebar material.
    private var backgroundStrength: Double {
        reducesTransparency || contrast == .increased ? GlassStyle.solid.sidebarStrength : glass.sidebarStrength
    }

    private var agentList: some View {
        // Two folders can share a name.
        let names = ProjectLabel.labels(for: store.listedFolders)
        let groups = store.sidebarGroups(matching: filter)
        return List(selection: $selection) {
            ForEach(groups) { group in
                let workspace = group.workspace
                Section {
                    ForEach(group.agents) { session in row(session) }
                } header: {
                    WorkspaceHeader(name: names[workspace.folder] ?? workspace.name, workspace: workspace,
                                    count: group.agents.count) {
                        onNewAgent(workspace.folder)
                    } onDelete: {
                        store.removeWorkspace(workspace)
                    }
                }
            }
        }
        .animation(motion.spring, value: groups.map(\.id))
        .animation(motion.spring, value: groups.flatMap(\.agents).map(\.id))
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
            } else if filter.isActive, groups.isEmpty {
                VStack(spacing: 8) {
                    Text("No agents match.")
                        .font(chrome.status)
                        .foregroundStyle(theme[.textSecondary])
                    Button("Clear Filter") { store.sidebarFilter = AgentFilter() }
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
        if store.showsFilterField(isEditing: isFiltering) {
            TextField("Filter agents", text: Bindable(store).sidebarFilter.text)
                .textFieldStyle(.roundedBorder)
                .focused($isFiltering)
                .accessibilityLabel("Filter agents by name or project")
                .onExitCommand { store.sidebarFilter.text = "" }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    @ViewBuilder private var sortBar: some View {
        // One folder has no order to choose.
        if store.listedFolders.count > 1 {
            HStack {
                Text("Folders")
                    .font(chrome.caption)
                    .foregroundStyle(theme[.textTertiary])
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Menu {
                    FolderOrderPicker(store: store)
                        .pickerStyle(.inline)
                        .labelsHidden()
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme[.textSecondary])
                        .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
                }
                .menuStyle(.button)
                .buttonStyle(RowButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort Folders: \(store.folderOrder.title)")
                .accessibilityLabel("Sort Folders")
                .accessibilityValue(store.folderOrder.title)
            }
            .padding(.leading, 16)
            // As close to the edge as the list lets the headers' + buttons come.
            .padding(.trailing, 2)
        }
    }

    /// In the footer: above the list, its arrival would push every row down.
    @ViewBuilder private var needsInputToggle: some View {
        let waiting = store.agentsNeedingInput
        if waiting > 0 {
            Toggle(isOn: Bindable(store).sidebarFilter.needsInputOnly) {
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
                        isUnread: session.hasUnreadDot, agent: session.id, tooltip: session.statusTooltip,
                        otherFolder: store.otherFolder(of: session))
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
                Button("Remove Agent…", systemImage: "trash", role: .destructive) {
                    store.pendingRemoval = session.id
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
}

/// Opens the tree over the panes, and is lit the way the selected agent's row is while it's there.
private struct AgentTreeButton: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @AllowedHighlights private var highlights
    @State private var isHovered = false
    @State private var openings = 0

    var body: some View {
        let isOpen = store.isTreeOpen
        Button { store.toggleTree() } label: {
            HStack(spacing: 10) {
                // As wide as an agent's avatar, so the names line up.
                TreeMark(openings: openings)
                    .foregroundStyle(theme[isOpen ? .accent : .textSecondary])
                    .frame(width: 26)
                Text("Agent Tree")
                    .font(chrome.name)
                    .foregroundStyle(theme[.textPrimary])
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, 7)
            .frame(minHeight: 32)
            .background { RowHighlight(fill: isOpen ? .selection : isHovered ? .cardFill : nil, fades: isOpen && highlights.accents) }
            .contentShape(RowButtonStyle.shape)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) {
            if isOpen {
                Capsule().fill(theme[.accent]).frame(width: 3).padding(.vertical, 6)
                    .accessibilityHidden(true)
            }
        }
        .onHover { isHovered = $0 }
        .help("\(isOpen ? "Hide" : "Show") Agent Tree (\(KeyboardShortcut.agentTree.symbols))")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        .onChange(of: isOpen) { if isOpen, highlights.sweep { openings += 1 } }
    }
}

/// The tree in miniature, one agent and two it started. Its branches grow out each time `openings` changes.
private struct TreeMark: View {
    let openings: Int
    /// The one at the root is larger, so it doesn't read as the Share symbol.
    private static let root: CGFloat = 6.5
    private static let dot: CGFloat = 4.5

    var body: some View {
        KeyframeAnimator(initialValue: 1.0, trigger: openings) { grown in
            ZStack {
                ForEach([true, false], id: \.self) { rises in
                    TreeBranch(rises: rises)
                        .trim(from: 0, to: grown)
                        .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                }
            }
            // From the middle of one dot to the middle of the next.
            .padding(.vertical, Self.dot / 2)
            .padding(.leading, Self.root / 2)
            .padding(.trailing, Self.dot / 2)
            .overlay(alignment: .leading) { Circle().frame(width: Self.root, height: Self.root) }
            .overlay(alignment: .topTrailing) { Circle().frame(width: Self.dot, height: Self.dot).scaleEffect(grown) }
            .overlay(alignment: .bottomTrailing) { Circle().frame(width: Self.dot, height: Self.dot).scaleEffect(grown) }
        } keyframes: { _ in
            MoveKeyframe(0)
            CubicKeyframe(1, duration: 0.45)
        }
        .frame(width: 21, height: 15)
        .accessibilityHidden(true)
    }
}

/// A line of the tree's own shape: one cubic curve, level at both ends.
private nonisolated struct TreeBranch: Shape {
    let rises: Bool

    func path(in rect: CGRect) -> Path {
        let end = CGPoint(x: rect.maxX, y: rises ? rect.minY : rect.maxY)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        // Past halfway from each end, so both ends stay level long enough to see at this size.
        path.addCurve(to: end, control1: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.midY),
                      control2: CGPoint(x: rect.maxX - rect.width * 0.75, y: end.y))
        return path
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

/// The folder sort choices, for the sidebar's menu and the View menu.
struct FolderOrderPicker: View {
    let store: AgentStore

    var body: some View {
        Picker("Sort Folders", selection: Bindable(store).folderOrder) {
            ForEach(FolderOrder.allCases) { order in
                Label(order.title, systemImage: order.symbol).tag(order)
            }
        }
    }
}

extension FolderOrder {
    fileprivate var symbol: String {
        switch self {
        case .oldestFirst: "calendar"
        case .newestFirst: "calendar.badge.plus"
        case .name: "textformat.abc"
        case .recentActivity: "clock"
        }
    }
}

private struct WorkspaceHeader: View {
    let name: String
    let workspace: Workspace
    let count: Int
    let onAdd: () -> Void
    let onDelete: () -> Void
    @State private var confirmsDeletion = false
    @Environment(AgentStore.self) private var store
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
        .help(workspace.folder.path(percentEncoded: false))
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([workspace.folder])
            }
            Button("New Agent Here", systemImage: "plus", action: onAdd)
            Divider()
            Button("Delete Workspace", systemImage: "trash", role: .destructive) {
                confirmsDeletion = true
            }
        }
        .alert("Delete \(name)?", isPresented: $confirmsDeletion, presenting: confirmsDeletion ? workspace : nil) { _ in
            Button("Cancel", role: .cancel) {}
            Button("Delete Workspace", role: .destructive, action: onDelete)
        } message: {
            Text(store.deletionWarning(for: $0))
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
    /// The folder the agent works in, when it's listed under another one.
    var otherFolder: String? = nil
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(AgentStore.self) private var store

    var body: some View {
        let tooltip = otherFolder.map { "\(tooltip)\nWorks in \($0)" } ?? tooltip
        HStack(spacing: 10) {
            AgentAvatar(harness: harness, state: state, isUnread: isUnread, size: 26, tooltip: tooltip)
            VStack(alignment: .leading, spacing: Layout.metadataSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name)
                        .font(chrome.name)
                        .foregroundStyle(theme[.textPrimary])
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let otherFolder {
                        HStack(spacing: 3) {
                            Image(systemName: "folder")
                            Text(otherFolder).truncationMode(.middle)
                        }
                        .font(chrome.caption)
                        .foregroundStyle(theme[.textTertiary])
                        .lineLimit(1)
                        // Room for the symbol and an ellipsis, which a long name would otherwise take.
                        .frame(minWidth: 34, alignment: .leading)
                    }
                }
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
        .accessibilityLabel(state.spokenRow(name: otherFolder.map { "\(name), works in \($0)" } ?? name,
                                            request: request, isUnread: isUnread))
        .accessibilityActions {
            if state.needsInput { Button("Show Request") { store.showRequest(of: agent) } }
        }
    }
}
