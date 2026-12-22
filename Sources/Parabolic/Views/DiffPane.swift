import SwiftUI
import ParabolicKit

/// The uncommitted git changes in a folder: a list of changed files beside their diffs. It reloads
/// when anything in the folder or its repository changes, and when an agent there edits a file.
struct DiffPane: View {
    let folder: URL
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome
    @State private var loads = DiffLoadState()
    @State private var request = DiffReveal()
    @State private var place = DiffPlace()
    @State private var notice: Notice?
    @State private var isLoading = false
    @State private var isStale = false
    @State private var isNarrow = false

    /// Below this the file list beside the diff would leave the diff too little room.
    private nonisolated static let narrowWidth: CGFloat = 621

    /// A passing remark over the diff. Its identity restarts the timer when the same one is said again.
    private struct Notice: Equatable {
        let id = UUID()
        let text: String
    }

    /// Edits the agents in this folder have reported.
    private var edits: Int {
        let workspace = store.workspaces.first { $0.folder == folder }
        return workspace.map { store.agents(in: $0).reduce(0) { $0 + $1.fileChanges } } ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneBar {
                Text(ReviewScope.title)
                    .font(chrome.name)
                    .foregroundStyle(theme[.textPrimary])
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if loads.isRefreshing {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Updating…").font(chrome.caption)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                }
                Button("Reload", systemImage: "arrow.clockwise") { reload() }
                    .help("Reload")
            }
            ScopeStrip(scope: ReviewScope(folderName: folder.lastPathComponent, checkout: loads.diff?.checkout,
                                          agents: store.agentCount(in: folder)),
                       path: folder.path, files: loads.diff?.files ?? [])
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { noticeBanner }
        }
        .background(theme[.surface])
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.narrowWidth } action: { isNarrow = $0 }
        .task(id: folder) {
            reload()
            await watch()
        }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
        .onChange(of: edits) { reload() }
        .onChange(of: store.revealedChange, initial: true) { _, reveal in
            guard let reveal, reveal.folder == folder else { return }
            request.ask(reveal, loadsStarted: loads.started)
            answerReveal()
            // Only a load begun after the request can say the file isn't there.
            reload()
        }
    }

    /// One load at a time, never cancelled midway, and one more after it if anything changed meanwhile.
    private func reload() {
        isStale = true
        guard !isLoading else { return }
        isLoading = true
        Task {
            while isStale {
                isStale = false
                loads.began()
                let load = loads.started
                let slow = Task {
                    try? await Task.sleep(for: DiffLoadState.progressDelay)
                    if !Task.isCancelled { loads.slowed(load: load) }
                }
                do {
                    loads.finished(.success(try await WorkingTreeDiff.load(folder: folder)))
                } catch {
                    loads.finished(.failure(error))
                }
                slow.cancel()
                answerReveal()
            }
            isLoading = false
        }
    }

    /// Reloads on a change in the folder to anything git doesn't ignore, and on one in the
    /// repository's own folder, also when that lies outside it, where `git add` and commits change things.
    private func watch() async {
        var folders = [folder]
        let git = await WorkingTreeDiff.gitDirectory(of: folder)
        if let git, !git.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") {
            folders.append(git)
        }
        for await paths in FolderWatch.changes(under: folders) {
            if await WorkingTreeDiff.isAffected(byChangesAt: paths, in: folder, gitDirectory: git) { reload() }
        }
    }

    private func answerReveal() {
        guard let asked = request.waiting else { return }
        let outcome = request.resolve(in: loads)
        guard request.waiting == nil else { return }
        store.finishReveal(asked)
        switch outcome {
        case .show(let file):
            place.show(file.id)
        case .missing(let path):
            let text = "\((path as NSString).lastPathComponent) has no uncommitted changes"
            notice = Notice(text: text)
            AccessibilityNotification.Announcement(text).post()
        case nil:
            break
        }
    }

    @ViewBuilder private var content: some View {
        switch loads.screen {
        case .blank:
            Color.clear
        case .loading:
            ProgressView("Loading changes…")
                .font(chrome.status)
                .foregroundStyle(theme[.textSecondary])
        case .failed(let failure):
            FailureView(failure: failure, retry: reload)
        case .empty:
            ContentUnavailableView("No uncommitted changes", systemImage: "checkmark.circle",
                                   description: Text("Nothing in this folder is new or edited."))
        case .files(let diff):
            DiffBrowser(diff: diff, isNarrow: isNarrow, place: $place)
        }
    }

    @ViewBuilder private var noticeBanner: some View {
        if let notice {
            Label(notice.text, systemImage: "info.circle")
                .font(chrome.status)
                .foregroundStyle(theme[.textPrimary])
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(theme[.surface], in: RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous).strokeBorder(theme[.cardStroke]))
                .padding(10)
        }
    }
}

/// Under the title: which folder and branch these changes are in, who else writes there, and how much
/// has changed.
private struct ScopeStrip: View {
    let scope: ReviewScope
    let path: String
    let files: [FileDiff]
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(scope.location)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(scope.location)\n\(path)")
                Spacer(minLength: 0)
                if !files.isEmpty { totals }
            }
            if let sharing = scope.sharing {
                Label(sharing, systemImage: "person.2")
            }
        }
        .font(chrome.status)
        .foregroundStyle(theme[.textSecondary])
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    private var totals: some View {
        HStack(spacing: 6) {
            Text(files.count == 1 ? "1 file" : "\(files.count) files").monospacedDigit()
            LineCounts(additions: files.reduce(0) { $0 + ($1.additions ?? 0) },
                       deletions: files.reduce(0) { $0 + ($1.deletions ?? 0) })
        }
        .lineLimit(1)
        .fixedSize()
    }
}

private struct FailureView: View {
    let failure: WorkingTreeDiff.Failure
    let retry: () -> Void
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        ContentUnavailableView {
            Label(failure.title, systemImage: symbol)
                .font(chrome.resultTitle)
                .foregroundStyle(theme[.textPrimary])
        } description: {
            Text(failure.explanation)
                .foregroundStyle(theme[.textSecondary])
        } actions: {
            Button("Retry", action: retry)
            if let detail = failure.detail {
                DisclosureGroup("Details") {
                    ScrollView {
                        Text(detail)
                            .font(type.codeSmall)
                            .foregroundStyle(theme[.textPrimary])
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 90)
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, 12)
            }
        }
    }

    private var symbol: String {
        switch failure {
        case .unreadable: "lock"
        case .notRepository: "folder.badge.questionmark"
        case .git: "exclamationmark.triangle"
        }
    }
}

/// The strip of controls at the top of a pane that isn't a conversation.
struct PaneBar<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: spacing) { content }
            .font(chrome.status)
            .foregroundStyle(theme[.textSecondary])
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.horizontal, Layout.rowInset)
            .padding(.vertical, Layout.metadataSpacing)
            .frame(minHeight: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }
}
