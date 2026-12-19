import SwiftUI
import AppKit
import ParabolicKit

struct AgentView: View {
    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @State private var draft = ComposerDraft()
    let session: AgentSession
    var showsRawOutput = false

    private var items: [TranscriptItem] { session.transcript.items }
    private var pending: ApprovalCard? { items.newestPendingApproval }

    private var hasTodos: Bool { session.transcript.todos.contains { $0.status != .completed } }

    var body: some View {
        Group {
            if items.isEmpty && session.status != .working {
                AgentWelcome(session: session, folder: workspace?.name)
            } else {
                TranscriptView(items: items, showsRawOutput: showsRawOutput, status: session.status, activity: session.transcript.activity,
                               verb: session.activityVerb(enabled: settings.showsClaudeVerbs),
                               keyTargetID: pending?.id, reveal: session.rowReveal)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if hasTodos {
                    TodoChecklist(todos: session.transcript.todos)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                composer
            }
            .animation(motion.spring, value: hasTodos)
        }
        .background(theme[.surface])
        .environment(\.composerDraft, draft)
        .environment(\.respondToCard, CardResponder(key: session.id,
                                                     answer: { session.answer(question: $0, $1) },
                                                     decide: { session.respond(toPlan: $0, $1) }))
        .environment(\.rewind, RewindAction(key: session.id, isEnabled: !session.status.isMidTurn) { id, attachments in
            if let text = session.rewind(to: id) { draft.put(text, attachments: attachments) }
        })
        .environment(\.respondToApproval, ApprovalResponder(key: session.id) { session.respond(to: $0, $1) })
        .environment(\.showChange, ChangeOpener(key: session.id) { [store] path in
            store.showChange(at: path, by: session.id)
        })
        .environment(\.agentIdentity, AgentIdentity(harness: session.record.harness.displayName,
                                                    symbol: session.record.harness.symbol,
                                                    model: session.record.model))
    }

    private var composer: some View {
        ComposerView(isWorking: session.status.isMidTurn,
                     harness: session.record.harness,
                     model: modelChoice,
                     permission: PermissionChoice(harness: session.record.harness, current: session.permissionMode,
                                                  isLocked: !session.canSetPermissionMode,
                                                  set: { session.setPermissionMode($0) }),
                     answerPending: pending.map { card in { session.respond(to: card.approval.id, $0) } },
                     folder: session.folder,
                     onSend: { session.submit($0, attachments: $1, commands: commands.table, set: settings.commandSet) },
                     onStop: { session.interrupt() })
    }

    private var workspace: Workspace? {
        store.workspaces.first { $0.id == session.record.workspaceID }
    }

    private var modelChoice: ModelChoice {
        var options = ModelCatalog.shared.options(for: session.record.harness)
        if !options.contains(where: { $0.id == session.record.model }) {
            options.insert(ModelOption(id: session.record.model, displayName: session.record.model), at: 0)
        }
        return ModelChoice(current: session.record.model, effort: session.record.effort,
                           fastMode: session.record.fastMode == true, fastStatus: session.fastModeStatus,
                           options: options,
                           setModel: { session.setModel($0) },
                           setEffort: { session.setEffort($0) },
                           setFastMode: { session.setFastMode($0) })
    }
}

/// A new agent's empty page: who it is, where it works, and a few first tasks to start from.
private struct AgentWelcome: View {
    let session: AgentSession
    let folder: String?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    private static let suggestions: [(symbol: String, title: String, prompt: String)] = [
        ("map", "Explain this project", "Explain how this project is structured: the main modules, how they fit together, and where to start reading."),
        ("ladybug", "Find a bug", "Look for a likely bug in this project, explain it, and propose a fix before changing anything."),
        ("checkmark.seal", "Add tests", "Find an important piece of code with no tests and add focused tests for it."),
        ("arrow.triangle.branch", "Review changes", "Review the uncommitted changes in this repository and point out bugs or risky spots."),
    ]

    var body: some View {
        // A small pane has no room for the suggestions.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 24) {
                header
                suggestions
            }
            header
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(spacing: 12) {
            AgentAvatar(harness: session.record.harness, status: session.status, size: 48)
            Text(session.record.name)
                .font(type.heading(1))
                .foregroundStyle(theme[.textPrimary])
            Text(subtitle)
                .font(type.secondary)
                .foregroundStyle(theme[.textSecondary])
        }
    }

    private var suggestions: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
            ForEach(Self.suggestions, id: \.title) { suggestion in
                Button { session.send(suggestion.prompt) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        IconTile(symbol: suggestion.symbol, size: 26, tint: .accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(suggestion.title)
                                .font(type.secondary.weight(.semibold))
                                .foregroundStyle(theme[.textPrimary])
                            Text(suggestion.prompt)
                                .font(type.caption)
                                .foregroundStyle(theme[.textSecondary])
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                }
                .buttonStyle(HoverCardStyle())
            }
        }
        .frame(maxWidth: 560)
    }

    private var subtitle: String {
        let place = folder.map { "in \($0)" } ?? ""
        return "\(session.record.harness.displayName) on \(session.record.model) \(place)"
            .trimmingCharacters(in: .whitespaces)
    }
}
