import SwiftUI
import ParabolicKit

/// At the end of a turn that wrote files: their names, the lines changed where the edits said, and one
/// way into the review.
struct ChangedFilesSummary: View {
    let changes: TurnChanges
    @Environment(\.showChange) private var showChange
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    /// The review lists every file; past this the summary only counts them.
    private static let limit = 8

    var body: some View {
        let files = changes.files
        if let first = files.first {
            let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
            VStack(alignment: .leading, spacing: Layout.metadataSpacing) {
                HStack(spacing: Layout.iconSpacing) {
                    Text(files.count == 1 ? "1 file edited this turn" : "\(files.count) files edited this turn")
                        .font(chrome.groupTitle.monospacedDigit())
                        .foregroundStyle(theme[.textPrimary])
                    Spacer(minLength: 8)
                    Button("Review") { showChange(first.path) }
                        .font(chrome.status)
                        .help("Show all uncommitted changes in this folder")
                }
                ForEach(files.prefix(Self.limit)) { file in row(file, among: files) }
                if files.count > Self.limit {
                    Text("and \(files.count - Self.limit) more")
                        .font(chrome.status.monospacedDigit())
                        .foregroundStyle(theme[.textSecondary])
                }
            }
            .padding(Layout.cardPadding)
            .background(theme[.cardFill], in: shape)
            .overlay(shape.strokeBorder(theme[.cardStroke]))
        }
    }

    private func row(_ file: TurnChanges.File, among files: [TurnChanges.File]) -> some View {
        let label = TurnChanges.label(file, among: files)
        return HStack(spacing: 6) {
            Text(label.name)
                .foregroundStyle(theme[.textPrimary])
                .layoutPriority(1)
            if let folder = label.folder {
                Text(folder).foregroundStyle(theme[.textSecondary])
            }
            Spacer(minLength: 8)
            if let counts = file.counts {
                LineCounts(additions: counts.additions, deletions: counts.deletions)
            }
        }
        .font(chrome.status)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(file.path)
        .accessibilityElement(children: .combine)
    }
}
