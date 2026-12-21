import SwiftUI
import AppKit
import ParabolicKit

/// A new chat before it has an agent: pick the project in the middle, the harness and model under
/// the message box. Sending creates the agent and sends the first message.
struct NewChatView: View {
    /// The pane it's in, which its unsent draft belongs to until there's an agent.
    let pane: UUID
    var initialFolder: URL?
    let onCreate: (AgentID) -> Void

    @Environment(AgentStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme

    @State private var harness = HarnessKind.allCases[0]
    /// nil until picked: the Settings default, else the harness's own default once its list loads.
    @State private var pickedModel: String?
    @State private var effort: String?
    @State private var fastMode = false
    /// nil until picked: the Settings default for the harness.
    @State private var pickedMode: PermissionMode?
    @State private var folder: URL?

    var body: some View {
        // A short split pane drops the mark, then scrolls the list, so the message box stays in view.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 18) {
                BrandMark(size: 40)
                projectPicker
            }
            .padding(32)
            projectPicker.padding(12)
            ScrollView { projectPicker.padding(12) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(draft: store.drafts.box(for: .newChat(pane: pane)),
                         isWorking: false,
                         harness: harness,
                         model: modelChoice,
                         permission: PermissionChoice(harness: harness, current: mode, set: { pickedMode = $0 }),
                         placeholder: folder == nil ? "Choose a project to start" : "Describe a task or ask a question",
                         canSend: folder != nil && !model.isEmpty,
                         onSwitchHarness: switchHarness,
                         folder: folder,
                         onSend: start,
                         onStop: {})
        }
        .background(theme[.surface])
        .onAppear {
            harness = settings.defaultHarness
            folder = initialFolder ?? settings.defaultFolder ?? store.workspaces.last?.folder
            resetModel()
        }
        .onChange(of: initialFolder) { if let initialFolder { folder = initialFolder } }
    }

    private var projectPicker: some View {
        ProjectPicker(folder: $folder, folders: recentFolders)
            .frame(maxWidth: 380)
    }

    /// Recent workspace folders, newest first, plus one chosen from the panel.
    private var recentFolders: [URL] {
        var urls = Array(store.workspaces.reversed().map(\.folder).prefix(5))
        if let folder, !urls.contains(folder) { urls.insert(folder, at: 0) }
        return urls
    }

    private var model: String {
        if let pickedModel { return pickedModel }
        let listed = ModelCatalog.shared.options(for: harness)
        return settings.defaultModel(for: harness) ?? (listed.first(where: \.isDefault) ?? listed.first)?.id ?? ""
    }

    private var mode: PermissionMode { pickedMode ?? settings.defaultMode(for: harness) }

    private var options: [ModelOption] {
        let listed = ModelCatalog.shared.options(for: harness)
        if model.isEmpty || listed.contains(where: { $0.id == model }) { return listed }
        return [ModelOption(id: model, displayName: model)] + listed
    }

    private var modelChoice: ModelChoice {
        ModelChoice(current: model, effort: effort, fastMode: fastMode, fastStatus: nil, options: options,
                    setModel: { pickedModel = $0 }, setEffort: { effort = $0 }, setFastMode: { fastMode = $0 })
    }

    private func switchHarness() {
        harness = harness.next
        resetModel()
    }

    private func resetModel() {
        pickedModel = nil
        effort = nil
        fastMode = false
        pickedMode = nil
    }

    private func start(_ text: String, _ attachments: [Attachment]) -> ComposerRequest? {
        let command = attachments.isEmpty ? commands.table.match(text, set: settings.commandSet, target: harness) : nil
        switch command?.action {
        case .app(.model): return .pickModel
        // There is nothing to clear yet.
        case .app(.clear) where command?.arguments.isEmpty == true: return nil
        default: break
        }
        guard let folder, !model.isEmpty else { return nil }
        let session = store.createAgent(harness: harness, model: model, folder: folder, permissionMode: mode)
        if effort != nil { session.setEffort(effort) }
        if fastMode { session.setFastMode(true) }
        let request = session.submit(text, attachments: attachments, commands: commands.table, set: settings.commandSet)
        onCreate(session.id)
        return request
    }
}

/// The projects a new chat can work in, newest first, with the chosen one checked.
private struct ProjectPicker: View {
    @Binding var folder: URL?
    let folders: [URL]
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        VStack(spacing: 0) {
            ForEach(folders, id: \.self) { url in
                Row(symbol: "folder", title: url.lastPathComponent, isChosen: url == folder) { folder = url }
                    .help(path(url))
            }
            if !folders.isEmpty { Divider().overlay(theme[.cardStroke]).padding(.vertical, 4) }
            Row(symbol: "folder.badge.plus", title: "Choose folder…", isChosen: false,
                action: chooseFolder)
        }
        .padding(6)
        .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme[.cardStroke]))
    }

    private func path(_ url: URL) -> String {
        (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder the agent works in."
        if panel.runModal() == .OK, let url = panel.url { folder = url }
    }

    private struct Row: View {
        let symbol: String
        let title: String
        let isChosen: Bool
        let action: () -> Void
        @State private var isHovered = false
        @Environment(\.theme) private var theme
        @Environment(\.typography) private var type

        var body: some View {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .frame(width: 18)
                        .foregroundStyle(theme[.textSecondary])
                    Text(title)
                        .font(type.body)
                        .foregroundStyle(theme[.textPrimary])
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isChosen {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme[.accent])
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(theme[.userBubble].opacity(isHovered ? 1 : 0),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        }
    }
}
