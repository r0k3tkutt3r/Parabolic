import SwiftUI
import ParabolicKit

struct RootView: View {
    @Environment(AgentStore.self) private var store
    @State private var selection: AgentID?
    @State private var showingNewAgent = false
    @Environment(\.theme) private var theme

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection, onNewAgent: newAgent)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            ZStack {
                theme[.surface].ignoresSafeArea()
                detail
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .sheet(isPresented: $showingNewAgent) {
            NewAgentSheet { selection = $0 }
        }
        .focusedSceneValue(\.newAgent, NewAgentAction(perform: newAgent))
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let session = store.session(id) {
            AgentView(session: session)
                .id(id)
        } else if store.sessions.isEmpty {
            ContentUnavailableView {
                Label("No Agents", systemImage: "sparkles")
            } description: {
                Text("Start an agent in a project folder to begin.")
            } actions: {
                Button("New Agent", action: newAgent)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        } else {
            ContentUnavailableView("No Agent Selected", systemImage: "sidebar.left",
                                   description: Text("Choose an agent from the sidebar."))
        }
    }

    private func newAgent() { showingNewAgent = true }
}
