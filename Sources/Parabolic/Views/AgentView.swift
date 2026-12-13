import SwiftUI
import ParabolicKit

struct AgentView: View {
    @Environment(AgentStore.self) private var store
    let session: AgentSession

    var body: some View {
        VStack(spacing: 0) {
            if session.transcript.items.isEmpty && session.status != .working {
                emptyState
            } else {
                TranscriptView(items: session.transcript.items, status: session.status)
            }
            ComposerView(isWorking: session.status == .working,
                         onSend: { session.send($0) },
                         onStop: { session.interrupt() })
        }
        .navigationTitle(session.record.name)
        .navigationSubtitle(session.record.model)
    }

    private var emptyState: some View {
        let folder = store.workspaces.first { $0.id == session.record.workspaceID }?.name
        return ContentUnavailableView(session.record.name, systemImage: "bubble.left",
                                      description: Text(folder.map { "Ask \(session.record.model) to work in \($0)." }
                                                        ?? "Send a message to begin."))
    }
}
