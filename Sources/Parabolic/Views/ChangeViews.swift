import SwiftUI
import ParabolicKit

/// Lines added and removed. The signs say which is which; the colors only repeat it.
struct LineCounts: View {
    let additions: Int?
    let deletions: Int?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            if let additions, additions > 0 { Text("+\(additions)").foregroundStyle(theme[.statusFinished]) }
            if let deletions, deletions > 0 { Text("−\(deletions)").foregroundStyle(theme[.statusError]) }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(additions: additions, deletions: deletions))
    }

    static func spoken(additions: Int?, deletions: Int?) -> String {
        [additions.flatMap { $0 > 0 ? "\($0) added" : nil }, deletions.flatMap { $0 > 0 ? "\($0) removed" : nil }]
            .compactMap(\.self).joined(separator: ", ")
    }
}

/// A letter for how a file changed, as git status names it.
struct ChangeBadge: View {
    let change: FileDiff.Change
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(change.letter)
            .font(chrome.caption.weight(.bold).monospaced())
            .foregroundStyle(theme[change.token])
            .frame(width: 14)
            .help(change.label)
            .accessibilityLabel(change.label)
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
