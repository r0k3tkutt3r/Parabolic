import AppKit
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

/// The Agent menu's way to the same alert.
struct RenameAgentAction: Equatable {
    let perform: @MainActor (AgentID) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension FocusedValues {
    @Entry var renameAgent: RenameAgentAction?
}

extension AgentStore {
    /// Copies an agent and opens the copy to the right of it, or below, or in the focused pane when there's no room.
    /// Beeps when the agent is mid-turn, which `SessionControlButtons` also disables.
    func forkAndOpen(_ id: AgentID) {
        guard let forked = fork(id) else { return NSSound.beep() }
        let room = paneRoom
        arrange { layout in
            if let pane = layout.panes.first(where: { $0.agent == id }) { layout.focus(pane.id) }
            if let axis = [PaneLayout.Axis.row, .column].first(where: { layout.splitRefusal($0, in: room) == nil }) {
                layout.split(axis, content: .agent(forked.id))
            } else {
                layout.show(forked.id)
            }
        }
        closeTree()
    }
}

/// What the Agent menu offers for one agent, as items of its row's menu.
struct SessionControlButtons: View {
    let session: AgentSession
    @Environment(AgentStore.self) private var store
    @Environment(\.requestRename) private var requestRename
    @Environment(\.requestStart) private var requestStart

    var body: some View {
        Button("Rename…", systemImage: "pencil") { requestRename(session) }
        Button("Fork", systemImage: "arrow.triangle.branch") { store.forkAndOpen(session.id) }
            .disabled(session.status.isMidTurn)
        Menu("Send Output To", systemImage: "arrowshape.turn.up.right") {
            ChainTargets(agent: session.id, store: store)
        }
        .disabled(store.sessions.count < 2)
        Button("When This Finishes…", systemImage: "clock") { requestStart(after: session.id) }
        Button("Show in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([session.folder])
        }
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
