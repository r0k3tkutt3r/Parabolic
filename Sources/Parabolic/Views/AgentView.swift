import SwiftUI
import ParabolicKit

struct AgentView: View {
    @Environment(AgentStore.self) private var store
    let session: AgentSession

    private var items: [TranscriptItem] { session.transcript.items }
    private var pending: ApprovalCard? { items.newestPendingApproval }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty && session.status != .working {
                emptyState
            } else {
                TranscriptView(items: items, status: session.status, keyTargetID: pending?.id)
            }
            ComposerView(isWorking: session.status.isMidTurn,
                         answerPending: pending.map { card in { session.respond(to: card.approval.id, $0) } },
                         onSend: { session.send($0) },
                         onStop: { session.interrupt() })
        }
        .environment(\.respondToApproval, ApprovalResponder(key: session.id) { session.respond(to: $0, $1) })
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
