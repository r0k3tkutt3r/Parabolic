import SwiftUI
import AppKit
import ParabolicKit

/// A new chat before it has an agent: pick the project in the middle, the harness and model under
/// the message box. Sending creates the agent and sends the first message.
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
    @FocusState private var isPickerFocused: Bool
    /// The store drops the draft as the pane closes, while this is still on its way out.
    @State private var held: DraftBox?

    private var draft: DraftBox { held ?? store.drafts.box(for: .newChat(pane: pane)) }
    private var harness: HarnessKind { draft.picks.harness ?? settings.defaultHarness }
    private var folder: URL? { draft.picks.folder }
    private var mode: PermissionMode { draft.picks.mode ?? settings.defaultMode(for: harness) }

    /// The picked one, else the Settings default, else the harness's own default once its list loads.
    private var model: String {
        if let picked = draft.picks.model { return picked }
        let listed = ModelCatalog.shared.options(for: harness)
        return settings.defaultModel(for: harness) ?? (listed.first(where: \.isDefault) ?? listed.first)?.id ?? ""
    }

    private var readiness: NewChatReadiness {
        NewChatReadiness(folder: folder, lostFolder: draft.picks.lostFolder, harness: harness,
                         models: ModelCatalog.shared.availability(for: harness), model: model)
    }

    var body: some View {
        let readiness = readiness
        VStack(spacing: 0) {
            // A split or short pane drops the mark, then scrolls, so the message box stays in view.
            ViewThatFits(in: .vertical) {
                page(readiness, showsMark: store.layout.panes.count == 1).padding(24)
                page(readiness, showsMark: false).padding(12)
                ScrollView { page(readiness, showsMark: false).padding(12) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            ComposerView(draft: draft,
                         isWorking: false,
                         harness: harness,
                         model: modelChoice,
                         permission: PermissionChoice(harness: harness, current: mode, set: { draft.picks.mode = $0 }),
                         placeholder: folder == nil ? "Choose a project to start" : "Describe a task or ask a question",
                         canSend: readiness.blocker == nil,
                         blockedReason: readiness.blocker?.reason,
                         onSwitchHarness: switchHarness,
                         onBacktab: { isPickerFocused = true },
                         folder: folder,
                         onSend: start,
                         onStop: {})
        }
        .background(theme[.surface])
        .onAppear {
            held = draft
            refresh()
        }
        // Coming back from installing a CLI, signing in or moving a folder.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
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

    private func page(_ readiness: NewChatReadiness, showsMark: Bool) -> some View {
        let isFirstProject = store.workspaces.isEmpty && folder == nil
        return VStack(spacing: 14) {
            if showsMark && isFirstProject { BrandMark(size: 42) }
            if isFirstProject {
                welcome
            } else {
                recentProjects
            }
            // The first page's button already asks for a project.
            if let blocker = readiness.folderBlocker, !isFirstProject || blocker != .noFolder {
                Label(blocker.reason, systemImage: "folder.badge.questionmark")
                    .font(chrome.status)
                    .foregroundStyle(theme[.textSecondary])
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil, let blocker = readiness.modelBlocker { modelNotice(blocker) }
        }
        .frame(maxWidth: 380)
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Text("Start your first agent")
                .font(chrome.pageTitle)
                .foregroundStyle(theme[.textPrimary])
                .accessibilityAddTraits(.isHeader)
            Text("Choose a folder for the agent to work in when you send your first message.")
                .font(chrome.name.weight(.regular))
                .foregroundStyle(theme[.textSecondary])
            Button("Choose Folder…", action: chooseFolder)
                .buttonStyle(FilledButtonStyle())
                .focusable()
                .focused($isPickerFocused)
                .onKeyPress(keys: [.return, .space]) { _ in
                    chooseFolder()
                    return .handled
                }
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var recentProjects: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent projects")
                .font(chrome.groupTitle)
                .foregroundStyle(theme[.textPrimary])
                .accessibilityAddTraits(.isHeader)
            ProjectPicker(folders: recentFolders, labels: labels, chosen: folder, isFocused: $isPickerFocused,
                          choose: choose, chooseFolder: chooseFolder, leave: { draft.focus() })
            Text("The agent starts when you send your first message.")
                .font(chrome.caption)
                .foregroundStyle(theme[.textSecondary])
                .fixedSize(horizontal: false, vertical: true)
        }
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

    /// Recent workspace folders, newest first, with the picked one among them.
    private var recentFolders: [URL] {
        let recent = store.workspaces.reversed().map(\.folder).filter(NewChatPicks.isFolder).prefix(5)
        guard let folder, !recent.contains(where: { $0.isSameFile(as: folder) }) else { return Array(recent) }
        return [folder] + recent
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
        ModelChoice(current: model, effort: draft.picks.effort, fastMode: draft.picks.fastMode, fastStatus: nil,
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
        let session = store.createAgent(harness: harness, model: model, folder: folder, permissionMode: mode)
        if let effort = draft.picks.effort { session.setEffort(effort) }
        if draft.picks.fastMode { session.setFastMode(true) }
        // The next new chat in this pane starts afresh.
        draft.picks = NewChatPicks()
        let request = session.submit(text, attachments: attachments, commands: commands.table, set: settings.commandSet)
        onCreate(session.id)
        return request
    }
}

private extension URL {
    func isSameFile(as other: URL) -> Bool { standardizedFileURL.path == other.standardizedFileURL.path }
}

/// The projects a new chat can work in, newest first, with the chosen one checked. With the
/// keyboard, the arrows move through the rows and Return or Space picks one.
private struct ProjectPicker: View {
    let folders: [URL]
    let labels: [URL: String]
    let chosen: URL?
    let isFocused: FocusState<Bool>.Binding
    let choose: (URL) -> Void
    let chooseFolder: () -> Void
    /// Back to the message box.
    let leave: () -> Void
    /// The row the arrows are on, counting the folder panel's after the folders.
    @State private var cursor = 0
    @Environment(\.theme) private var theme

    private var chosenRow: Int? { folders.firstIndex { url in chosen.map(url.isSameFile) ?? false } }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(folders.enumerated()), id: \.element) { index, url in
                Row(symbol: "folder", title: labels[url] ?? url.lastPathComponent, isChosen: index == chosenRow,
                    isUnderCursor: isFocused.wrappedValue && cursor == index) { choose(url) }
                    .help((url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
            }
            if !folders.isEmpty { Divider().overlay(theme[.cardStroke]).padding(.vertical, 4) }
            Row(symbol: "folder.badge.plus", title: "Choose Folder…", isChosen: false,
                isUnderCursor: isFocused.wrappedValue && cursor == folders.count, action: chooseFolder)
        }
        .padding(6)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme[.cardStroke]))
        .focusable()
        .focused(isFocused)
        .focusEffectDisabled()
        .onChange(of: isFocused.wrappedValue) { cursor = chosenRow ?? 0 }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(keys: [.return, .space]) { _ in
            if folders.indices.contains(cursor) { choose(folders[cursor]) } else { chooseFolder() }
            return .handled
        }
        .onKeyPress(.escape) {
            leave()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Projects")
    }

    private func move(_ step: Int) -> KeyPress.Result {
        cursor = min(max(cursor + step, 0), folders.count)
        return .handled
    }

    private struct Row: View {
        let symbol: String
        let title: String
        let isChosen: Bool
        let isUnderCursor: Bool
        let action: () -> Void
        @State private var isHovered = false
        @Environment(\.theme) private var theme
        @Environment(\.chrome) private var chrome

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .frame(width: 18)
                        .foregroundStyle(theme[.textSecondary])
                        .accessibilityHidden(true)
                    Text(title)
                        .font(chrome.name)
                        .foregroundStyle(theme[.textPrimary])
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if isChosen {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme[.accent])
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme[isChosen ? .selection : .userBubble].opacity(isChosen || isHovered ? 1 : 0), in: shape)
                .overlay(shape.strokeBorder(theme[.accent], lineWidth: 2).opacity(isUnderCursor ? 1 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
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
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(theme[.accent], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}
