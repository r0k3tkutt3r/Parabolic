import SwiftUI
import ParabolicKit

struct AgentView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    let session: AgentSession

    private var items: [TranscriptItem] { session.transcript.items }
    private var pending: ApprovalCard? { items.newestPendingApproval }

    var body: some View {
        Group {
            if items.isEmpty && session.status != .working {
                emptyState
            } else {
                TranscriptView(items: items, status: session.status, keyTargetID: pending?.id)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(isWorking: session.status.isMidTurn,
                         harness: session.record.harness,
                         model: modelChoice,
                         answerPending: pending.map { card in { session.respond(to: card.approval.id, $0) } },
                         onSend: { session.send($0) },
                         onStop: { session.interrupt() })
        }
        .background(theme[.surface])
        .environment(\.respondToApproval, ApprovalResponder(key: session.id) { session.respond(to: $0, $1) })
        .navigationTitle(session.record.name)
        .navigationSubtitle(workspaceName ?? "")
    }

    private var workspaceName: String? {
        store.workspaces.first { $0.id == session.record.workspaceID }?.name
    }

    private var modelChoice: ComposerView.ModelChoice {
        var options = AgentStore.models(for: session.record.harness)
        if !options.contains(session.record.model) { options.insert(session.record.model, at: 0) }
        return .init(current: session.record.model, options: options) { session.setModel($0) }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: session.record.harness.symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(theme[.accent])
            Text(session.record.name)
                .font(type.heading(2))
                .foregroundStyle(theme[.textPrimary])
            Text(workspaceName.map { "Ask \(session.record.model) to work in \($0)." } ?? "Send a message to begin.")
                .font(type.secondary)
                .foregroundStyle(theme[.textSecondary])
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
