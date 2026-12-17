import SwiftUI
import ParabolicKit

/// The uncommitted git changes in a folder. It reloads whenever an agent there starts or stops working.
struct DiffPane: View {
    let folder: URL
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @State private var loaded: Result<WorkingTreeDiff, any Error>?
    @State private var reloads = 0

    private struct Trigger: Equatable {
        let folder: URL
        let statuses: [AgentStatus]
        let reloads: Int
    }

    private var trigger: Trigger {
        let workspace = store.workspaces.first { $0.folder == folder }
        return Trigger(folder: folder, statuses: workspace.map { store.agents(in: $0).map(\.status) } ?? [], reloads: reloads)
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneBar {
                Text(folder.lastPathComponent)
                    .lineLimit(1)
                    .help(folder.path)
                Spacer(minLength: 4)
                Button("Reload", systemImage: "arrow.clockwise") { reloads += 1 }
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme[.surface])
        .task(id: trigger) {
            do {
                let diff = try await WorkingTreeDiff.load(folder: folder)
                if !Task.isCancelled { loaded = .success(diff) }
            } catch {
                if !Task.isCancelled { loaded = .failure(error) }
            }
        }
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !diff.untracked.isEmpty {
                        row("New files", .file)
                        ForEach(diff.untracked, id: \.self) { row($0, .added) }
                    }
                    ForEach(diff.lines) { row($0.text, $0.kind) }
                }
                .padding(.bottom, 12)
                .textSelection(.enabled)
            }
        }
    }

    private func row(_ text: String, _ kind: WorkingTreeDiff.Line.Kind) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(kind == .file ? type.codeSmall.weight(.semibold) : type.codeSmall)
            .foregroundStyle(theme[kind == .header || kind == .hunk ? .textTertiary : .textPrimary])
            .padding(.horizontal, 12)
            .padding(.vertical, 1)
            .padding(.top, kind == .file ? 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint(kind))
    }

    private func tint(_ kind: WorkingTreeDiff.Line.Kind) -> Color {
        switch kind {
        case .added: theme[.diffAdd]
        case .removed: theme[.diffRemove]
        default: .clear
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
