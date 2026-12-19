import SwiftUI
import AppKit
import ParabolicKit
import ThinkingOrbs

struct SidebarView: View {
    @Environment(AgentStore.self) private var store
    @Binding var selection: AgentID?
    let onNewAgent: (URL?) -> Void
    @State private var pendingRemoval: AgentSession?
    @Environment(\.theme) private var theme
    @Environment(\.glass) private var glass
    @Environment(\.motion) private var motion
    @Environment(AppSettings.self) private var settings
    @Environment(KeepAwake.self) private var keepAwake

    var body: some View {
        List(selection: $selection) {
            ForEach(store.workspaces) { workspace in
                let agents = store.agents(in: workspace)
                Section {
                    ForEach(agents) { session in
                        AgentRow(name: session.record.name, harness: session.record.harness,
                                 status: session.status, attention: Attention(session),
                                 detail: detail(for: session))
                            .tag(session.id)
                            .contextMenu {
                                SessionControlButtons(session: session)
                                Divider()
                                Button("Remove Agent", systemImage: "trash", role: .destructive) {
                                    pendingRemoval = session
                                }
                            }
                    }
                } header: {
                    WorkspaceHeader(name: workspace.name, folder: workspace.folder, count: agents.count) {
                        onNewAgent(workspace.folder)
                    }
                }
            }
        }
        .environment(\.sidebarRowSize, rowSize)
        .scrollContentBackground(glass == .solid ? .hidden : .automatic)
        .background { if glass == .solid { theme[.sidebar].ignoresSafeArea() } }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .overlay {
            if store.workspaces.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(theme[.textTertiary])
                    Text("Agents appear here, grouped by project folder.")
                        .font(.callout)
                        .foregroundStyle(theme[.textSecondary])
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            }
        }
        .toolbar {
            ToolbarItem {
                Button("New Agent", systemImage: "square.and.pencil") { onNewAgent(nil) }
                    .help("New Agent (⌘N)")
            }
        }
        .confirmationDialog("Remove this agent?", isPresented: removalBinding, presenting: pendingRemoval) { session in
            Button("Remove \(session.record.name)", role: .destructive) { store.removeAgent(session.id) }
        } message: { _ in
            Text("Its conversation history is deleted.")
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            UsageMeter(readings: store.usage.readings)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            TokenBurnCard()
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            brandBar
        }
    }

    private var brandBar: some View {
        HStack(spacing: 8) {
            BrandMark(size: 18)
            Text("Parabolic")
                .font(.callout.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
            Spacer(minLength: 0)
            if keepAwake.isHeld {
                Label("Awake", systemImage: "cup.and.saucer.fill")
                    .font(.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .help("Your Mac won't idle to sleep while agents work. Turn this off in Settings > Agents.")
                    .accessibilityLabel("Keeping your Mac awake")
                    .transition(.opacity)
            }
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(theme[.textSecondary])
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .animation(motion.spring, value: keepAwake.isHeld)
        .overlay(alignment: .top) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    /// What the row's second line says: the state when it needs attention, otherwise the last thing
    /// the user asked, so agents are told apart by their work rather than their names.
    private func detail(for session: AgentSession) -> AgentRow.Detail {
        switch session.status {
        case .working:
            return .activity(session.transcript.activity ?? .thinking, verb: session.activityVerb(enabled: settings.showsClaudeVerbs))
        case .awaitingApproval: return .status("Needs your approval")
        case .error: return .status("Stopped with an error")
        case .waitingForReset:
            let reset = session.record.wait?.until.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            return .status(reset.map { "Waiting for reset, \($0)" } ?? session.status.label)
        case .idle, .finished:
            if session.hasUnseenResult { return .status(Attention.finished.label) }
            for item in session.transcript.items.reversed() {
                if case .user(_, let text, _) = item { return .prompt(text) }
            }
            return .prompt("\(session.record.model) · no messages yet")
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

private struct WorkspaceHeader: View {
    let name: String
    let folder: URL
    let count: Int
    let onAdd: () -> Void
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 11, weight: .medium))
            Text(name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text("\(count)")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(theme[.textTertiary])
            Spacer(minLength: 0)
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("New agent in \(name)")
            .accessibilityLabel("New agent in \(name)")
        }
        .foregroundStyle(theme[.textSecondary])
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .help(folder.path(percentEncoded: false))
        .contextMenu {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
            Button("New Agent Here", systemImage: "plus", action: onAdd)
        }
    }
}

struct AgentRow: View {
    enum Detail: Equatable {
        case status(String)
        case activity(AgentActivity, verb: String? = nil)
        case prompt(String)
    }

    let name: String
    let harness: HarnessKind
    let status: AgentStatus
    var attention: Attention? = nil
    let detail: Detail
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(harness: harness, status: status, attention: attention, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme[.textPrimary])
                    .lineLimit(1)
                switch detail {
                case .status(let text):
                    Text(text)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme[attention?.token ?? status.colorToken])
                        .lineLimit(1)
                case .activity(let activity, let verb):
                    ThinkingOrbLabel(activity.label(verb: verb) + "…", design: activity.orb, size: .small, diameter: 12,
                                     isPaused: motion.reduced)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme[status.colorToken])
                case .prompt(let text):
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(theme[.textSecondary])
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

#Preview("Rows") {
    List {
        AgentRow(name: "Refactor parser", harness: .claude, status: .working, detail: .activity(.tool(.searching)))
        AgentRow(name: "Fix flaky test", harness: .codex, status: .idle, detail: .prompt("Why does the second test fail on CI?"))
        AgentRow(name: "Upgrade deps", harness: .claude, status: .error, detail: .status("Stopped with an error"))
        AgentRow(name: "Write docs", harness: .codex, status: .awaitingApproval, detail: .status("Needs your approval"))
    }
    .frame(width: 260, height: 240)
}
