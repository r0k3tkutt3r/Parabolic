import SwiftUI
import AppKit
import ParabolicKit

/// A new chat before it has an agent: pick the project beside the glass, the harness and model under the
/// message box. Sending creates the agent and sends the first message.
struct NewChatView: View {
    /// The pane it's in, which its unsent draft and picks belong to until there's an agent.
    let pane: UUID
    var initialFolder: URL?
    let onCreate: (AgentID) -> Void

    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.toolbarOverlap) private var toolbarOverlap
    @FocusState private var isPickerFocused: Bool
    @State private var entryStep = 0
    @State private var launcher = GlassLauncher()
    /// The store drops the draft as the pane closes, while this is still on its way out.
    @State private var held: DraftBox?

    /// What it sent with, which it goes on showing while it fades out.
    @State private var sent: NewChatPicks?

    private var draft: DraftBox { held ?? store.drafts.box(for: .newChat(pane: pane)) }
    private var picks: NewChatPicks { sent ?? draft.picks }
    private var harness: HarnessKind { picks.harness ?? settings.defaultHarness }
    private var folder: URL? { picks.folder }
    private var mode: PermissionMode { picks.mode ?? settings.defaultMode(for: harness) }

    /// The picked one, else the Settings default, else the harness's own default once its list loads.
    private var model: String {
        if let picked = picks.model { return picked }
        let listed = ModelCatalog.shared.options(for: harness)
        return settings.defaultModel(for: harness) ?? (listed.first(where: \.isDefault) ?? listed.first)?.id ?? ""
    }

    private var readiness: NewChatReadiness {
        NewChatReadiness(folder: folder, lostFolder: picks.lostFolder, harness: harness,
                         models: ModelCatalog.shared.availability(for: harness), model: model)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = OpeningLayout(size: CGSize(width: proxy.size.width, height: proxy.size.height + toolbarOverlap))
            ZStack(alignment: .topLeading) {
                if let glass = layout.glass {
                    GlassStage(glass: glass, chosen: folder, launcher: launcher)
                        .padding(.top, -toolbarOverlap)
                        .accessibilityHidden(true)
                }
                if layout.listTop > 0 {
                    // Quiets the glass's shadow, which falls behind the names.
                    LinearGradient(colors: [theme[.surface].opacity(0), theme[.surface].opacity(0.75)], startPoint: .top,
                                   endPoint: UnitPoint(x: 0.5, y: 0.1))
                        .padding(.top, layout.listTop - toolbarOverlap)
                        .allowsHitTesting(false)
                }
                page(layout)
            }
        }
        .background(theme[.surface])
        .onAppear {
            held = draft
            refresh()
        }
        // Coming back from installing a CLI, signing in or moving a folder.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func page(_ layout: OpeningLayout) -> some View {
        let readiness = readiness
        return VStack(spacing: 0) {
            // A pane too short for the projects scrolls them, so the message box stays in view.
            ViewThatFits(in: .vertical) {
                projects(readiness, layout, maxListHeight: layout.maxListHeight)
                ScrollView { projects(readiness, layout, maxListHeight: .infinity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: layout.isWide ? .leading : .bottomLeading)
            .padding(.top, max(0, layout.listTop - toolbarOverlap))
            ComposerView(draft: draft,
                         isWorking: false,
                         harness: harness,
                         model: modelChoice,
                         permission: PermissionChoice(harness: harness, current: mode, set: { draft.picks.mode = $0 }),
                         placeholder: folder == nil ? "Choose a project to start" : "Describe a task or ask a question",
                         canSend: readiness.blocker == nil,
                         blockedReason: readiness.blocker?.reason,
                         onSwitchHarness: switchHarness,
                         onBacktab: { enterPicker(0) },
                         onArrow: enterPicker,
                         folder: folder,
                         isOverArt: layout.glass != nil,
                         onSend: start,
                         onStop: {})
        }
    }

    /// `step` rows from the chosen project.
    private func enterPicker(_ step: Int) {
        entryStep = step
        isPickerFocused = true
    }

    private func refresh() {
        if draft.picks.harness == nil { draft.picks.harness = settings.defaultHarness }
        settleFolder()
        ModelCatalog.shared.reload(harness)
    }

    private func settleFolder() {
        draft.picks.settle(fallbacks: [initialFolder, settings.defaultFolder] + store.workspaces.reversed().map(\.folder),
                           hasDraft: draft.hasInput)
    }

    private func projects(_ readiness: NewChatReadiness, _ layout: OpeningLayout, maxListHeight: CGFloat) -> some View {
        let isFirstProject = store.workspaces.isEmpty && folder == nil
        return VStack(alignment: .leading, spacing: 14) {
            if isFirstProject {
                welcome(isCompact: layout.isCompact)
            } else {
                ProjectPicker(folders: folders, labels: labels, chosen: folder, isCompact: layout.isCompact,
                              maxHeight: maxListHeight, entryStep: $entryStep, isFocused: $isPickerFocused,
                              choose: choose, chooseFolder: chooseFolder) { typed in
                    draft.text += typed
                    draft.focus()
                }
            }
            Group {
                // The first page's button already asks for a project.
                if let blocker = readiness.folderBlocker, !isFirstProject || blocker != .noFolder {
                    Label(blocker.reason, systemImage: "folder.badge.questionmark")
                        .font(chrome.status)
                        .foregroundStyle(theme[.textSecondary])
                        .fixedSize(horizontal: false, vertical: true)
                }
                if folder != nil, let blocker = readiness.modelBlocker { modelNotice(blocker) }
            }
            // In line with the names.
            .padding(.leading, isFirstProject ? 0 : 26)
        }
        .frame(maxWidth: min(layout.listWidth, 440), alignment: .leading)
        .padding(.leading, layout.leading)
        .padding(.vertical, 12)
    }

    private func welcome(isCompact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose a folder\nto start")
                .font(chrome.welcome(isCompact: isCompact))
                .tracking(isCompact ? -0.5 : -0.9)
                .foregroundStyle(theme[.textPrimary])
                .accessibilityAddTraits(.isHeader)
            Text("Your agents read and edit the files inside it.")
                .font(chrome.settingTitle)
                .foregroundStyle(theme[.textSecondary])
                .padding(.top, 8)
            Button("Choose Folder…", action: chooseFolder)
                .buttonStyle(FilledButtonStyle())
                .focusable()
                .focused($isPickerFocused)
                .onKeyPress(keys: [.return, .space]) { _ in
                    chooseFolder()
                    return .handled
                }
                .padding(.top, 22)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func modelNotice(_ blocker: NewChatBlocker) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if case .loadingModels = blocker {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                }
                Text(blocker.reason)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: 8) {
                if case .modelsUnavailable = blocker {
                    Button("Try Again") { ModelCatalog.shared.reload(harness) }
                }
                Button("Use \(harness.next.displayName)", action: switchHarness)
            }
            .controlSize(.small)
        }
        .font(chrome.status)
        .foregroundStyle(theme[.textSecondary])
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme[.cardStroke]))
    }

    /// Every workspace folder, newest first, with the picked one among them.
    private var folders: [URL] {
        let known = store.workspaces.reversed().map(\.folder).filter(NewChatPicks.isFolder)
        guard let folder, !known.contains(where: { $0.isSameFile(as: folder) }) else { return known }
        return [folder] + known
    }

    /// Told apart from every project, as the sidebar does, not only from the ones listed here.
    private var labels: [URL: String] {
        var all = store.workspaces.map(\.folder)
        if let folder, !all.contains(where: { $0.isSameFile(as: folder) }) { all.append(folder) }
        return ProjectLabel.labels(for: all)
    }

    private func choose(_ url: URL) {
        draft.picks.choose(url)
        settleFolder()
        draft.focus()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder the agent works in."
        if panel.runModal() == .OK, let url = panel.url { choose(url) }
    }

    private var options: [ModelOption] {
        let listed = ModelCatalog.shared.options(for: harness)
        if model.isEmpty || listed.contains(where: { $0.id == model }) { return listed }
        return [ModelOption(id: model, displayName: model)] + listed
    }

    private var modelChoice: ModelChoice {
        ModelChoice(current: model, effort: picks.effort, fastMode: picks.fastMode, fastStatus: nil,
                    options: options,
                    setModel: { draft.picks.model = $0 }, setEffort: { draft.picks.effort = $0 },
                    setFastMode: { draft.picks.fastMode = $0 })
    }

    private func switchHarness() {
        draft.picks.switchHarness(to: harness.next)
        ModelCatalog.shared.reload(harness)
    }

    private func start(_ text: String, _ attachments: [Attachment]) -> ComposerRequest? {
        let command = commands.table.submission(text, hasAttachments: !attachments.isEmpty,
                                                set: settings.commandSet, target: harness).command
        switch command?.action {
        // These need no agent.
        case .app(let app) where app.composerRequest != nil: return app.composerRequest
        // There is nothing to clear yet.
        case .app(.clear) where command?.arguments.isEmpty == true: return nil
        default: break
        }
        // The project may have gone since the page last looked.
        settleFolder()
        guard let folder, readiness.blocker == nil else { return .keepDraft }
        launcher.launch()
        let session = store.createAgent(harness: harness, model: model, folder: folder, permissionMode: mode)
        if let effort = draft.picks.effort { session.setEffort(effort) }
        if draft.picks.fastMode { session.setFastMode(true) }
        // The next new chat in this pane starts afresh.
        sent = draft.picks
        draft.picks = NewChatPicks()
        let request = session.submit(text, attachments: attachments, commands: commands.table, set: settings.commandSet)
        onCreate(session.id)
        return request
    }
}

/// The one action a page asks for first.
private struct FilledButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(chrome.groupTitle)
            .foregroundStyle(theme[.onAccent])
            .padding(.horizontal, 18)
            .frame(height: 38)
            .background(theme[.accent], in: .capsule)
            .contentShape(.capsule)
            .modifier(PressEffect(isPressed: configuration.isPressed))
    }
}
