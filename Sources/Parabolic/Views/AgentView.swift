import SwiftUI
import AppKit
import ParabolicKit

struct AgentView: View {
    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @Environment(\.isFocusedPane) private var isFocusedPane
    @Environment(\.appearsActive) private var windowIsActive
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    /// The permission card Return moved the keyboard to.
    @State private var selection = RequestSelection()
    @State private var composerHandle = ComposerHandle()
    /// A rewind waiting for the user's go-ahead.
    @State private var rewinding: PendingRewind?
    let session: AgentSession
    var showsRawOutput = false

    private var items: [TranscriptItem] { session.transcript.items }
    private var pending: [PendingRequest] { session.transcript.pendingRequests }
    private var draft: DraftBox { store.drafts.box(for: .agent(session.id)) }

    private var pendingQuestions: Set<ApprovalID> {
        Set(items.compactMap { if case .question(let card) = $0, card.state == .pending { card.question.id } else { nil } })
    }

    private var hasTodos: Bool { session.transcript.todos.contains { $0.status != .completed } }

    private var composerActivity: ComposerActivity {
        ComposerActivity(status: session.status,
                         permitsBand: isFocusedPane && windowIsActive && !motion.reduced && !reducesMotion
                             && !reducesTransparency && contrast != .increased,
                         hasPendingRequest: !pending.isEmpty)
    }

    var body: some View {
        let pending = pending
        // Stacked, not inset: a row under the message box would show around it and take its clicks.
        VStack(spacing: 0) {
            Group {
                if items.isEmpty && session.status != .working {
                    AgentWelcome(session: session, folder: workspace.map {
                        ProjectLabel.labels(for: store.workspaces.map(\.folder))[$0.folder] ?? $0.name
                    })
                } else {
                    TranscriptView(items: items, showsRawOutput: showsRawOutput, status: session.status, activity: session.transcript.activity,
                                   verb: session.activityVerb(enabled: settings.showsClaudeVerbs),
                                   keyTargetID: selection.target(in: pending), reveal: session.rowReveal,
                                   takeReveal: { session.takeReveal() },
                                   find: session.find)
                        .environment(\.pausesActivityOrbs, composerActivity.showsBand)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) {
                if hasTodos {
                    TodoChecklist(todos: session.transcript.todos)
                        .transition(.opacity)
                }
                if session.canContinue { ContinueBar(proceed: { session.continueTurn() }) }
                if let setAside = draft.setAside {
                    SetAsideBar(setAside: setAside,
                                restore: { draft.restoreSetAside() },
                                dismiss: { draft.dismissSetAside() })
                }
                composer
            }
            .animation(motion.ease, value: hasTodos)
        }
        .background(theme[.surface])
        .environment(\.composerDraft, draft)
        .environment(\.respondToCard, CardResponder(key: session.id,
                                                     answer: { session.answer(question: $0, $1) },
                                                     decide: { session.respond(toPlan: $0, $1) }))
        .environment(\.rewind, RewindAction(key: session.id, isEnabled: !session.status.isMidTurn) { row, attachments in
            askToRewind(to: row, attachments: attachments)
        })
        .environment(\.requestKeys, RequestKeys(key: session.id, composer: composerHandle,
                                                answer: { answer($0, $1) },
                                                leave: { selection.clear() }))
        .environment(\.respondToApproval, ApprovalResponder(key: session.id) { session.respond(to: $0, $1) })
        .environment(\.showChange, ChangeOpener(key: session.id) { [store] path in
            store.showChange(at: path, by: session.id)
        })
        .environment(\.agentIdentity, AgentIdentity(harness: session.record.harness.displayName,
                                                    symbol: session.record.harness.symbol,
                                                    model: session.record.model))
        .onChange(of: pending) { selection.reconcile(pending) }
        .onChange(of: isFocusedPane) { selection.clear() }
        .onChange(of: pendingQuestions, initial: true) { draft.keepAnswers(for: pendingQuestions) }
        .alert("Rewind to this message?", isPresented: Binding(get: { rewinding != nil }, set: { if !$0 { rewinding = nil } }),
               presenting: rewinding) { pendingRewind in
            Button("Rewind", role: .destructive) { rewind(to: pendingRewind.row, attachments: pendingRewind.attachments) }
            Button("Cancel", role: .cancel) {}
        } message: { pendingRewind in
            Text(pendingRewind.explanation)
        }
    }

    private func review() {
        if let row = selection.review(session.transcript.pendingRequests) { session.reveal(row: row) }
    }

    /// Answers the card in `row` only if it is still the selected one.
    private func answer(_ row: String, _ decision: ApprovalDecision) {
        guard selection.target(in: session.transcript.pendingRequests) == row else { return }
        for case .approval(let card) in items where card.id == row {
            session.respond(to: card.approval.id, decision)
        }
    }

    private func askToRewind(to row: String, attachments: [Attachment]) {
        guard let summary = RewindSummary(rewindingTo: row, in: items) else { return }
        let displacingDraft = draft.draftAtRisk != nil
        if summary.needsConfirmation(displacingDraft: displacingDraft) {
            rewinding = PendingRewind(row: row, attachments: attachments,
                                      explanation: summary.explanation(displacingDraft: displacingDraft))
        } else {
            rewind(to: row, attachments: attachments)
        }
    }

    private func rewind(to row: String, attachments: [Attachment]) {
        if let text = session.rewind(to: row) { draft.put(text, attachments: attachments) }
    }

    private var composer: some View {
        ComposerView(draft: draft,
                     isWorking: session.status.isMidTurn,
                     canStop: session.canStop,
                     activity: composerActivity,
                     harness: session.record.harness,
                     model: modelChoice,
                     permission: PermissionChoice(harness: session.record.harness, current: session.permissionMode,
                                                  isLocked: !session.canSetPermissionMode,
                                                  set: { session.setPermissionMode($0) }),
                     reviewRequest: pending.isEmpty ? nil : { review() },
                     handle: composerHandle,
                     // Only when there is one: this runs on every keystroke, and the transcript needn't redraw.
                     onInput: { if selection != RequestSelection() { selection.clear() } },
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

private struct PendingRewind {
    let row: String
    let attachments: [Attachment]
    let explanation: String
}

/// Asks whether a turn another agent started goes on now that its usage limit has reset.
private struct ContinueBar: View {
    let proceed: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "play.circle")
                .foregroundStyle(theme[.textSecondary])
                .accessibilityHidden(true)
            Text("The usage limit has reset")
                .foregroundStyle(theme[.textSecondary])
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Continue", action: proceed)
                .buttonStyle(.bordered)
                .help("Go on with the turn another agent started")
        }
        .font(chrome.status)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme[.surface], in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme[.cardStroke]))
        .composerColumn()
    }
}

/// Offers back what a rewind pushed out of the message box.
private struct SetAsideBar: View {
    let setAside: SetAside
    let restore: () -> Void
    let dismiss: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .foregroundStyle(theme[.textSecondary])
                .accessibilityHidden(true)
            Text(setAside.isRewoundMessage ? "The rewound message was set aside" : "Your draft was set aside")
                .foregroundStyle(theme[.textSecondary])
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(setAside.isRewoundMessage ? "Restore message" : "Restore draft", action: restore)
                .buttonStyle(.bordered)
                .help("Swap it with what's in the message box")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme[.textSecondary])
                    .frame(width: 18, height: 18)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Discard what was set aside")
            .accessibilityLabel("Discard what was set aside")
        }
        .font(chrome.status)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme[.surface], in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme[.cardStroke]))
        .composerColumn()
    }
}

/// A new agent's empty page: who it is, where it works, and a few first tasks to start from.
private struct AgentWelcome: View {
    let session: AgentSession
    let folder: String?
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    private static let suggestions: [(symbol: String, title: String, prompt: String)] = [
        ("map", "Explain this project", "Explain how this project is structured: the main modules, how they fit together, and where to start reading."),
        ("ladybug", "Find a bug", "Look for a likely bug in this project, explain it, and propose a fix before changing anything."),
        ("checkmark.seal", "Add tests", "Find an important piece of code with no tests and add focused tests for it."),
        ("arrow.triangle.branch", "Review changes", "Review the uncommitted changes in this repository and point out bugs or risky spots."),
    ]

    var body: some View {
        // A split or short pane drops the large avatar first, then the suggestions.
        ViewThatFits(in: .vertical) {
            page(showsAvatar: store.layout.panes.count == 1, showsSuggestions: true).padding(32)
            page(showsAvatar: false, showsSuggestions: true).padding(12)
            page(showsAvatar: false, showsSuggestions: false).padding(12)
            ScrollView { page(showsAvatar: false, showsSuggestions: false).padding(12) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func page(showsAvatar: Bool, showsSuggestions: Bool) -> some View {
        VStack(spacing: 24) {
            header(showsAvatar: showsAvatar)
            if showsSuggestions { suggestions }
        }
    }

    private func header(showsAvatar: Bool) -> some View {
        VStack(spacing: 12) {
            if showsAvatar {
                AgentAvatar(harness: session.record.harness, state: session.displayState(), size: 48)
            }
            Text(session.record.name)
                .font(type.heading(1))
                .foregroundStyle(theme[.textPrimary])
            Text(subtitle)
                .font(type.secondary)
                .foregroundStyle(theme[.textSecondary])
        }
        .multilineTextAlignment(.center)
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
