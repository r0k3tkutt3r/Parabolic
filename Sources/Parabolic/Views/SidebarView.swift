import SwiftUI
import ParabolicKit

struct SidebarView: View {
    @Environment(AgentStore.self) private var store
    @Binding var selection: AgentID?
    let onNewAgent: () -> Void
    @State private var pendingRemoval: AgentSession?
    @Environment(\.theme) private var theme
    @Environment(\.glass) private var glass
    @Environment(AppSettings.self) private var settings

    var body: some View {
        List(selection: $selection) {
            ForEach(store.workspaces) { workspace in
                Section {
                    ForEach(store.agents(in: workspace)) { session in
                        AgentRow(name: session.record.name, model: session.record.model, status: session.status)
                            .tag(session.id)
                            .contextMenu {
                                Button("Remove Agent", systemImage: "trash", role: .destructive) {
                                    pendingRemoval = session
                                }
                            }
                    }
                } header: {
                    Label(workspace.name, systemImage: "folder")
                        .help(workspace.folder.path(percentEncoded: false))
                }
            }
        }
        .environment(\.sidebarRowSize, rowSize)
        .scrollContentBackground(glass == .solid ? .hidden : .automatic)
        .background { if glass == .solid { theme[.sidebar].ignoresSafeArea() } }
        .overlay {
            if store.workspaces.isEmpty {
                ContentUnavailableView {
                    Label("No Workspaces", systemImage: "folder.badge.plus")
                } description: {
                    Text("Agents appear here, grouped by project folder.")
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button("New Agent", systemImage: "square.and.pencil", action: onNewAgent)
                    .help("New Agent (⌘N)")
            }
        }
        .confirmationDialog("Remove this agent?", isPresented: removalBinding, presenting: pendingRemoval) { session in
            Button("Remove \(session.record.name)", role: .destructive) { store.removeAgent(session.id) }
        } message: { _ in
            Text("Its conversation history is deleted.")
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

struct AgentRow: View {
    let name: String
    let model: String
    let status: AgentStatus
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
                .foregroundStyle(theme[status.colorToken])
                .symbolEffect(.pulse, isActive: status == .working && !motion.reduced)
                .help(status.label)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if status == .awaitingApproval {
                    Text(status.label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme[status.colorToken])
                        .lineLimit(1)
                } else {
                    Text(model)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

#Preview("Rows") {
    List {
        AgentRow(name: "Refactor parser", model: "opus", status: .working)
        AgentRow(name: "Fix flaky test", model: "sonnet", status: .idle)
        AgentRow(name: "Upgrade deps", model: "haiku", status: .error)
        AgentRow(name: "Write docs", model: "opus", status: .awaitingApproval)
    }
    .frame(width: 240, height: 200)
}
