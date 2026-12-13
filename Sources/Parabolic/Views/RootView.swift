import SwiftUI
import ParabolicKit

struct RootView: View {
    @Environment(AgentStore.self) private var store
    @State private var selection: AgentID?
    @State private var newAgent: NewAgentRequest?
    @Environment(\.theme) private var theme

    /// Opens the New Agent sheet, preset to a folder when one is given.
    struct NewAgentRequest: Identifiable {
        let id = UUID()
        var folder: URL?
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection) { newAgent = NewAgentRequest(folder: $0) }
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            ZStack {
                theme[.surface].ignoresSafeArea()
                detail
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .sheet(item: $newAgent) { request in
            NewAgentSheet(initialFolder: request.folder) { selection = $0 }
        }
        .focusedSceneValue(\.newAgent, NewAgentAction { newAgent = NewAgentRequest() })
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let session = store.session(id) {
            AgentView(session: session)
                .id(id)
        } else {
            HomeView(hasAgents: !store.sessions.isEmpty) { newAgent = NewAgentRequest(folder: $0) }
        }
    }
}

/// Shown when no agent is open: the mark, one clear action, and the folders worked in recently.
private struct HomeView: View {
    let hasAgents: Bool
    let onNewAgent: (URL?) -> Void
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 14) {
                BrandMark(size: 44)
                Text(hasAgents ? "Pick up where you left off" : "Start your first agent")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(theme[.textPrimary])
                Text(hasAgents ? "Choose an agent from the sidebar, or start a new one in a project."
                               : "Point Claude Code or Codex at a project folder and give it a task.")
                    .font(.body)
                    .foregroundStyle(theme[.textSecondary])
                    .multilineTextAlignment(.center)
            }

            Button {
                onNewAgent(nil)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text("New Agent")
                    Text("⌘N").opacity(0.7)
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent projects")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme[.textSecondary])
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                        ForEach(recent) { workspace in
                            Button { onNewAgent(workspace.folder) } label: {
                                ProjectCard(workspace: workspace, agentCount: store.agents(in: workspace).count)
                            }
                            .buttonStyle(HoverCardStyle())
                            .help("New agent in \(workspace.name)")
                        }
                    }
                }
                .frame(maxWidth: 560)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recent: [Workspace] { Array(store.workspaces.reversed().prefix(4)) }
}

private struct ProjectCard: View {
    let workspace: Workspace
    let agentCount: Int
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "folder", size: 30, tint: .accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(theme[.textPrimary])
                    .lineLimit(1)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
            Text(agentCount == 1 ? "1 agent" : "\(agentCount) agents")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(theme[.textTertiary])
        }
        .padding(12)
    }

    private var path: String {
        (workspace.folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}
