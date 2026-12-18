import SwiftUI
import ParabolicKit

/// The name being typed for an agent that is being renamed.
struct RenameDraft {
    var session: AgentSession?
    var text = ""
}

/// How anything that lists agents asks the window to rename one.
struct RenameRequest {
    var action: @MainActor (AgentSession) -> Void = { _ in }
    @MainActor func callAsFunction(_ session: AgentSession) { action(session) }
}

extension EnvironmentValues {
    @Entry var requestRename = RenameRequest()
}

/// The File menu's way to the same alert.
struct RenameAgentAction: Equatable {
    let perform: @MainActor (AgentID) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension FocusedValues {
    @Entry var renameAgent: RenameAgentAction?
}

extension AgentStore {
    /// Copies an agent and opens the copy to the right of it, or in the focused pane when there's no room.
    /// Beeps when the agent is mid-turn, which `SessionControlButtons` also disables.
    func forkAndOpen(_ id: AgentID) {
        guard let forked = fork(id) else { return NSSound.beep() }
        arrange { layout in
            if let pane = layout.panes.first(where: { $0.agent == id }) { layout.focus(pane.id) }
            if layout.canSplit { layout.split(.row, content: .agent(forked.id)) } else { layout.show(forked.id) }
        }
    }
}

/// Rename and Fork, as items of whatever menu holds them.
struct SessionControlButtons: View {
    let session: AgentSession
    @Environment(AgentStore.self) private var store
    @Environment(\.requestRename) private var requestRename

    var body: some View {
        Button("Rename…", systemImage: "pencil") { requestRename(session) }
        Button("Fork", systemImage: "arrow.triangle.branch") { store.forkAndOpen(session.id) }
            .disabled(session.status.isMidTurn)
    }
}

/// The pane header's and toolbar's menu of session controls.
struct SessionMenu: View {
    let session: AgentSession

    var body: some View {
        Menu("Session", systemImage: "ellipsis.circle") {
            SessionControlButtons(session: session)
        }
        .menuIndicator(.hidden)
        .help("Rename or fork this agent")
    }
}

extension View {
    /// The alert that asks for an agent's new name.
    func renameAlert(_ draft: Binding<RenameDraft>) -> some View {
        alert("Rename Agent", isPresented: Binding(get: { draft.wrappedValue.session != nil },
                                                   set: { if !$0 { draft.wrappedValue.session = nil } })) {
            TextField("Name", text: draft.text)
            Button("Rename") { draft.wrappedValue.session?.rename(draft.wrappedValue.text) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The agent's own session list shows the new name too.")
        }
    }
}
