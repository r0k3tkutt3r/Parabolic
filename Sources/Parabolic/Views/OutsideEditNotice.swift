import SwiftUI
import ParabolicKit

/// A strip saying that workspaces.json was edited while Parabolic ran, and where that edit went.
struct OutsideEditNotice: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        if let copy = store.outsideEdit {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(theme[.accent])
                    .accessibilityHidden(true)
                Text("workspaces.json was changed outside Parabolic. Parabolic kept that change in \(copy.lastPathComponent) and saved its own. Quit Parabolic before editing the file.")
                    .foregroundStyle(theme[.textPrimary])
                    // Without a limit, the window's least height is this text's at the narrowest width.
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                Button("Dismiss", systemImage: "xmark") { store.dismissOutsideEdit() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme[.textSecondary])
            }
            .font(chrome.status)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(theme[.cardFill])
            .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        }
    }
}
