import SwiftUI
import ParabolicKit

/// The uncommitted git changes in a folder: a list of changed files beside their diffs. It reloads
/// when anything in the folder or its repository changes, and when an agent there edits a file.
struct DiffPane: View {
    let folder: URL
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @State private var loaded: Result<WorkingTreeDiff, any Error>?
    @State private var selection: FileDiff.ID?
    /// A file asked for before the diff that has it loaded.
    @State private var pendingReveal: String?
    @State private var isLoading = false
    @State private var isStale = false

    /// Edits the agents in this folder have reported.
    private var edits: Int {
        let workspace = store.workspaces.first { $0.folder == folder }
        return workspace.map { store.agents(in: $0).reduce(0) { $0 + $1.fileChanges } } ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneBar {
                Text(folder.lastPathComponent)
                    .lineLimit(1)
                    .help(folder.path)
                if let diff = shown, !diff.isEmpty { DiffTotals(files: diff.files) }
                Spacer(minLength: 4)
                Button("Reload", systemImage: "arrow.clockwise") { reload() }
                    .help("Reload")
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme[.surface])
        .task(id: folder) {
            reload()
            await watch()
        }
        .onChange(of: edits) { reload() }
        .onChange(of: store.revealedChange, initial: true) { _, reveal in
            guard let reveal, reveal.folder == folder else { return }
            pendingReveal = reveal.path
            revealPending()
        }
    }

    private var shown: WorkingTreeDiff? {
        if case .success(let diff) = loaded { diff } else { nil }
    }

    /// One load at a time, never cancelled midway, and one more after it if anything changed meanwhile.
    private func reload() {
        isStale = true
        guard !isLoading else { return }
        isLoading = true
        Task {
            while isStale {
                isStale = false
                do {
                    let diff = try await WorkingTreeDiff.load(folder: folder)
                    if diff != shown { loaded = .success(diff) }
                } catch {
                    loaded = .failure(error)
                }
                revealPending()
            }
            isLoading = false
        }
    }

    /// Reloads on any change in the folder, and in the repository's own folder when that lies
    /// outside it, where `git add` and commits change things.
    private func watch() async {
        var folders = [folder]
        if let git = await WorkingTreeDiff.gitDirectory(of: folder),
           !git.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") {
            folders.append(git)
        }
        for await _ in FolderWatch.changes(under: folders) { reload() }
    }

    private func revealPending() {
        guard let path = pendingReveal, let diff = shown else { return }
        // The agent's own edit is in the folder, not yet staged.
        let match = [FileDiff.Area.unstaged, .untracked, .staged].lazy
            .compactMap { area in diff.files.first { $0.area == area && $0.path == path } }.first
        guard let match else { return }
        selection = match.id
        pendingReveal = nil
    }

    @ViewBuilder private var content: some View {
        switch loaded {
        case nil:
            Color.clear
        case .failure(let error):
            ContentUnavailableView("Can’t show changes", systemImage: "exclamationmark.triangle", description: Text(String(describing: error)))
        case .success(let diff) where diff.isEmpty:
            ContentUnavailableView("No uncommitted changes", systemImage: "checkmark.circle")
        case .success(let diff):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    FileList(diff: diff, selection: $selection).frame(width: 240)
                    Rectangle().fill(theme[.divider]).frame(width: 1)
                    DiffList(files: diff.files, selection: selection).frame(minWidth: 380)
                }
                VStack(spacing: 0) {
                    FileList(diff: diff, selection: $selection).frame(height: 150)
                    Rectangle().fill(theme[.divider]).frame(height: 1)
                    DiffList(files: diff.files, selection: selection)
                }
            }
        }
    }
}

/// Lines added and removed across every file.
private struct DiffTotals: View {
    let files: [FileDiff]
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 6) {
            Text(files.count == 1 ? "1 file" : "\(files.count) files")
            LineCounts(additions: files.reduce(0) { $0 + ($1.additions ?? 0) },
                       deletions: files.reduce(0) { $0 + ($1.deletions ?? 0) })
        }
        .font(type.caption)
        .lineLimit(1)
        .fixedSize()
    }
}

private struct LineCounts: View {
    let additions: Int?
    let deletions: Int?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            if let additions, additions > 0 { Text("+\(additions)").foregroundStyle(theme[.statusFinished]) }
            if let deletions, deletions > 0 { Text("−\(deletions)").foregroundStyle(theme[.statusError]) }
        }
        .monospacedDigit()
    }
}

/// The changed files, grouped by where they stand: staged, changed since, and new to git.
private struct FileList: View {
    let diff: WorkingTreeDiff
    @Binding var selection: FileDiff.ID?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(FileDiff.Area.allCases, id: \.self) { area in
                    let files = diff.files(in: area)
                    if !files.isEmpty {
                        Text("\(area.title) · \(files.count)")
                            .font(type.caption.weight(.semibold))
                            .foregroundStyle(theme[.textTertiary])
                            .padding(.horizontal, 8)
                            .padding(.top, 10)
                            .padding(.bottom, 3)
                        ForEach(files) { file in row(file) }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 8)
        }
    }

    private func row(_ file: FileDiff) -> some View {
        let isSelected = selection == file.id
        return Button { selection = file.id } label: {
            HStack(spacing: 6) {
                ChangeBadge(change: file.change)
                HStack(spacing: 4) {
                    Text((file.path as NSString).lastPathComponent)
                        .foregroundStyle(theme[.textPrimary])
                    let folder = (file.path as NSString).deletingLastPathComponent
                    if !folder.isEmpty {
                        Text(folder)
                            .foregroundStyle(theme[.textTertiary])
                            .truncationMode(.head)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if file.body == .binary {
                    Text("binary").foregroundStyle(theme[.textTertiary])
                } else {
                    LineCounts(additions: file.additions, deletions: file.deletions)
                }
            }
            .font(type.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? theme[.accent].opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(file.path)
        .accessibilityLabel("\(file.path), \(file.change.label), \(file.area.title)")
    }
}

/// A letter for how a file changed, as git status names it.
private struct ChangeBadge: View {
    let change: FileDiff.Change
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        Text(change.letter)
            .font(type.caption.weight(.bold).monospaced())
            .foregroundStyle(theme[change.token])
            .frame(width: 14)
            .help(change.label)
    }
}

/// One row of the diff list. Every file's rows sit in one lazy list, so each needs an id unique
/// across all of them.
private enum DiffRow: Identifiable {
    case header(FileDiff)
    case note(id: String, text: String)
    case hunk(id: String, text: String)
    case line(id: String, DiffLine, gutter: CGFloat)

    var id: String {
        switch self {
        case .header(let file): file.id
        case .note(let id, _), .hunk(let id, _), .line(let id, _, _): id
        }
    }

    static func rows(_ files: [FileDiff]) -> [DiffRow] {
        files.flatMap { file -> [DiffRow] in
            var rows: [DiffRow] = [.header(file)]
            func note(_ text: String) { rows.append(.note(id: "\(file.id)#note\(rows.count)", text: text)) }
            if let mode = file.modeChange { note("Mode \(mode)") }
            switch file.body {
            case .binary:
                note("Binary file not shown")
            case .tooLarge:
                note("Too large to show")
            case .hunks(let hunks) where hunks.isEmpty:
                if file.modeChange == nil { note(file.change == .deleted || file.change == .untracked ? "Empty file" : "No changes to lines") }
            case .hunks(let hunks):
                let gutter = gutterWidth(hunks)
                for (h, hunk) in hunks.enumerated() {
                    rows.append(.hunk(id: "\(file.id)#\(h)", text: hunk.header))
                    for (l, line) in hunk.lines.enumerated() {
                        rows.append(.line(id: "\(file.id)#\(h).\(l)", line, gutter: gutter))
                    }
                }
            }
            return rows
        }
    }

    /// Wide enough for the longest line number in the file.
    private static func gutterWidth(_ hunks: [Hunk]) -> CGFloat {
        let largest = hunks.lazy.flatMap(\.lines).map { max($0.oldNumber ?? 0, $0.newNumber ?? 0) }.max() ?? 0
        return CGFloat(max(String(largest).count, 2)) * 7.5 + 8
    }
}

/// Every file's diff, one after another, scrolled to the selected file.
private struct DiffList: View {
    let rows: [DiffRow]
    let selection: FileDiff.ID?
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    init(files: [FileDiff], selection: FileDiff.ID?) {
        rows = DiffRow.rows(files)
        self.selection = selection
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .header(let file): FileHeader(file: file)
                        case .note(_, let text): note(text)
                        case .hunk(_, let text): hunk(text)
                        case .line(_, let line, let gutter): LineRow(line: line, gutter: gutter)
                        }
                    }
                }
                .padding(.bottom, 12)
                .textSelection(.enabled)
            }
            .onChange(of: selection, initial: true) { _, id in
                guard let id else { return }
                // After layout, so a file far down the lazy list has somewhere to scroll to.
                DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(type.caption)
            .foregroundStyle(theme[.textTertiary])
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private func hunk(_ text: String) -> some View {
        Text(text)
            .font(type.codeSmall)
            .foregroundStyle(theme[.textTertiary])
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme[.codeBackground])
    }
}

private struct FileHeader: View {
    let file: FileDiff
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 8) {
            ChangeBadge(change: file.change)
            Group {
                switch file.change {
                case .renamed(let from), .copied(let from): Text("\(from) → \(file.path)")
                default: Text(file.path)
                }
            }
            .font(type.codeSmall.weight(.semibold))
            .foregroundStyle(theme[.textPrimary])
            .lineLimit(1)
            .truncationMode(.head)
            Spacer(minLength: 8)
            LineCounts(additions: file.additions, deletions: file.deletions).font(type.caption)
            Text(file.area.title)
                .font(type.caption)
                .foregroundStyle(theme[.textTertiary])
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme[.cardFill])
        .overlay(alignment: .top) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .padding(.top, 10)
    }
}

/// One line of a hunk: its old and new numbers, the mark for how it changed, and the text.
private struct LineRow: View {
    let line: DiffLine
    let gutter: CGFloat
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Text(mark)
                .foregroundStyle(markColor)
                .frame(width: 18)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(theme[line.kind == .noNewlineAtEnd ? .textTertiary : .textPrimary])
                .italic(line.kind == .noNewlineAtEnd)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 12)
        }
        .font(type.codeSmall)
        .padding(.vertical, 1)
        .background(background)
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? " ")
            .monospacedDigit()
            .foregroundStyle(theme[.textTertiary])
            .frame(width: gutter, alignment: .trailing)
            .padding(.trailing, 4)
            .textSelection(.disabled)
    }

    private var mark: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        // A space, not nothing: empty text has no baseline to align the row on.
        case .context, .noNewlineAtEnd: " "
        }
    }

    private var markColor: Color {
        switch line.kind {
        case .added: theme[.statusFinished]
        case .removed: theme[.statusError]
        case .context, .noNewlineAtEnd: .clear
        }
    }

    private var background: Color {
        switch line.kind {
        case .added: theme[.diffAdd]
        case .removed: theme[.diffRemove]
        case .context, .noNewlineAtEnd: .clear
        }
    }
}

extension FileDiff.Area {
    var title: String {
        switch self {
        case .staged: "Staged"
        case .unstaged: "Changed"
        case .untracked: "Untracked"
        }
    }
}

extension FileDiff.Change {
    var letter: String {
        switch self {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .typeChanged: "T"
        case .conflicted: "!"
        case .untracked: "U"
        case .renamed: "R"
        case .copied: "C"
        }
    }

    var label: String {
        switch self {
        case .added: "Added"
        case .modified: "Modified"
        case .deleted: "Deleted"
        case .typeChanged: "Type changed"
        case .conflicted: "Merge conflict"
        case .untracked: "New, untracked"
        case .renamed(let from): "Renamed from \(from)"
        case .copied(let from): "Copied from \(from)"
        }
    }

    var token: ColorToken {
        switch self {
        case .added, .untracked: .statusFinished
        case .deleted, .conflicted: .statusError
        case .modified, .typeChanged, .renamed, .copied: .statusWorking
        }
    }
}

/// The strip of controls at the top of a pane that isn't a conversation.
struct PaneBar<Content: View>: View {
    var spacing: CGFloat = 10
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: spacing) { content }
            .font(type.secondary)
            .foregroundStyle(theme[.textSecondary])
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }
}
