import SwiftUI
import ParabolicKit

struct RootView: View {
    @Environment(AgentStore.self) private var store
    @State private var selection: AgentID?
    /// The new chat shown while no agent is selected. A fresh id clears what was typed.
    @State private var newChat = NewChat()
    @Environment(\.theme) private var theme

    struct NewChat {
        var id = UUID()
        var folder: URL?
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection) { startNewChat(in: $0) }
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            ZStack {
                theme[.surface].ignoresSafeArea()
                detail
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .focusedSceneValue(\.newAgent, NewAgentAction { startNewChat(in: nil) })
    }

    private func startNewChat(in folder: URL?) {
        newChat = NewChat(folder: folder)
        selection = nil
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let session = store.session(id) {
            AgentView(session: session)
                .id(id)
        } else {
            NewChatView(initialFolder: newChat.folder) { selection = $0 }
                .id(newChat.id)
        }
    }
}
