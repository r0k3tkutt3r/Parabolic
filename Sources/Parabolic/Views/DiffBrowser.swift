import SwiftUI
import ParabolicKit

/// Where a reader is in the diff: the file they picked or were sent to, and where to scroll next.
struct DiffPlace: Equatable {
    var selection: FileDiff.ID?
    /// Where the view was last sent, which outranks the top row while it stays on screen.
    var landed: DiffOutline.Cursor?
    /// The row to scroll to, cleared once done, so asking for the same row again scrolls again.
    var jump: String?

    mutating func go(to cursor: DiffOutline.Cursor) {
        landed = cursor
        jump = cursor.headerID
    }

    mutating func show(_ file: FileDiff.ID) {
        selection = file
        go(to: DiffOutline.Cursor(file: file, hunk: nil, atStart: true))
    }
}

/// The rows on screen. Observed only by the bar that names the current file, so scrolling doesn't
/// redraw the diff.
@MainActor @Observable
private final class VisibleRows {
    var ids: Set<String> = []
}

/// Every changed file's diff with the ways around them: the file list, beside the diff or folded into
/// the bar above it, and steps from change to change.
struct DiffBrowser: View {
    let diff: WorkingTreeDiff
    let isNarrow: Bool
    @Binding var place: DiffPlace
    @State private var document = DiffDocument()
    @State private var visible = VisibleRows()
    @State private var showsFiles = false
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            if !isNarrow {
                FileList(diff: diff, selection: place.selection) { place.show($0) }
                    .frame(width: 240)
                Rectangle().fill(theme[.divider]).frame(width: 1)
            }
            VStack(spacing: 0) {
                CurrentFileBar(document: document, visible: visible, place: place, isNarrow: isNarrow,
                               showsFiles: $showsFiles, show: show, step: step)
                DiffList(rows: document.rows, selection: place.selection, isCompact: isNarrow,
                         visible: visible, jump: $place.jump)
                    .focusable()
                    .focused($isFocused)
                    .simultaneousGesture(TapGesture().onEnded { isFocused = true })
                    .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                        guard press.modifiers.contains(.option), !press.modifiers.contains(.command) else { return .ignored }
                        step(press.key == .downArrow)
                        return .handled
                    }
                    .accessibilityHidden(isNarrow && showsFiles)
                    // Over the diff rather than above it, which keeps the diff's place and gives a short
                    // pane's list the same room.
                    .overlay {
                        if isNarrow && showsFiles {
                            FileList(diff: diff, selection: place.selection) { show($0) }
                                .background(theme[.surface])
                        }
                    }
            }
        }
        .onChange(of: diff, initial: true) { document = DiffDocument(diff.files) }
    }

    private func show(_ file: FileDiff.ID) {
        showsFiles = false
        place.show(file)
    }

    private func step(_ forward: Bool) {
        let cursor = document.cursor(landed: place.landed, visible: visible.ids)
        guard let stop = forward ? document.outline.next(from: cursor) : document.outline.previous(from: cursor) else { return }
        showsFiles = false
        place.go(to: DiffOutline.Cursor(stop))
        isFocused = true
    }
}

/// The current file, held above the diff, with the steps to the next change. In a narrow pane it also
/// opens the file list and moves from file to file.
private struct CurrentFileBar: View {
    let document: DiffDocument
    let visible: VisibleRows
    let place: DiffPlace
    let isNarrow: Bool
    @Binding var showsFiles: Bool
    let show: (FileDiff.ID) -> Void
    let step: (Bool) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        let cursor = document.cursor(landed: place.landed, visible: visible.ids)
        let outline = document.outline
        let current = cursor.flatMap { document.file($0.file) } ?? document.files.first
        HStack(spacing: 8) {
            if let current {
                if isNarrow {
                    Button { showsFiles.toggle() } label: {
                        HStack(spacing: 6) {
                            DisclosureChevron(isExpanded: showsFiles)
                            name(current)
                        }
                        .frame(minHeight: 24)
                        .contentShape(.rect)
                    }
                    .help(showsFiles ? "Hide the file list" : "Show the file list")
                    .accessibilityLabel("\(current.path), \(showsFiles ? "hide" : "show") the file list")
                } else {
                    name(current)
                }
                Spacer(minLength: 0)
                if let position = outline.position(of: current.id) {
                    Text("\(position) of \(outline.files.count)")
                        .font(chrome.caption)
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel("File \(position) of \(outline.files.count)")
                }
                if isNarrow {
                    HStack(spacing: 0) {
                        arrow("Previous file", "chevron.left", to: outline.file(-1, from: current.id))
                        arrow("Next file", "chevron.right", to: outline.file(1, from: current.id))
                    }
                }
                HStack(spacing: 0) {
                    control("Previous change (⌥↑)", "arrow.up", isEnabled: outline.previous(from: cursor) != nil) { step(false) }
                    control("Next change (⌥↓)", "arrow.down", isEnabled: outline.next(from: cursor) != nil) { step(true) }
                }
            }
        }
        .foregroundStyle(theme[.textSecondary])
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    private func name(_ file: FileDiff) -> some View {
        HStack(spacing: 6) {
            ChangeBadge(change: file.change)
            Text(file.path)
                .font(chrome.status)
                .foregroundStyle(theme[.textPrimary])
                .lineLimit(1)
                .truncationMode(.head)
                .help(file.path)
        }
    }

    private func arrow(_ title: String, _ symbol: String, to file: FileDiff.ID?) -> some View {
        control(title, symbol, isEnabled: file != nil) { file.map(show) }
    }

    private func control(_ title: String, _ symbol: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 24)
                .contentShape(.rect)
        }
        .disabled(!isEnabled)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The changed files, grouped by where they stand: staged, changed since, and new to git.
private struct FileList: View {
    let diff: WorkingTreeDiff
    let selection: FileDiff.ID?
    let show: (FileDiff.ID) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(FileDiff.Area.allCases, id: \.self) { area in
                    let files = diff.files(in: area)
                    if !files.isEmpty {
                        Text("\(area.title) · \(files.count)")
                            .font(chrome.caption.weight(.semibold))
                            .foregroundStyle(theme[.textSecondary])
                            .padding(.horizontal, 8)
                            .padding(.top, 10)
                            .padding(.bottom, 3)
                            .accessibilityAddTraits(.isHeader)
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
        let counts = LineCounts.spoken(additions: file.additions, deletions: file.deletions)
        return Button { show(file.id) } label: {
            HStack(spacing: 6) {
                ChangeBadge(change: file.change)
                HStack(spacing: 4) {
                    Text((file.path as NSString).lastPathComponent)
                        .foregroundStyle(theme[.textPrimary])
                        .fontWeight(isSelected ? .semibold : .regular)
                        .layoutPriority(1)
                    let folder = (file.path as NSString).deletingLastPathComponent
                    if !folder.isEmpty {
                        Text(folder)
                            .foregroundStyle(theme[.textSecondary])
                            .truncationMode(.head)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                if file.body == .binary {
                    Text("binary").foregroundStyle(theme[.textSecondary])
                } else {
                    LineCounts(additions: file.additions, deletions: file.deletions)
                }
            }
            .font(chrome.status)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? theme[.accent].opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(file.path)
        .accessibilityLabel([file.path, file.change.label, file.area.title, counts].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The diff as rows, built once per load rather than as the reader scrolls.
private struct DiffDocument {
    let files: [FileDiff]
    let outline: DiffOutline
    let rows: [DiffRow]
    /// Each row's position, and which file and hunk it is in.
    private let places: [String: (order: Int, cursor: DiffOutline.Cursor)]

    init(_ files: [FileDiff] = []) {
        self.files = files
        outline = DiffOutline(files: files)
        rows = DiffRow.rows(files)
        var places: [String: (Int, DiffOutline.Cursor)] = [:]
        var file = ""
        var hunk: Int?
        for (order, row) in rows.enumerated() {
            var atStart = false
            switch row {
            case .header(let header): (file, hunk, atStart) = (header.id, nil, true)
            case .hunk: (hunk, atStart) = (hunk.map { $0 + 1 } ?? 0, true)
            case .note, .line: break
            }
            places[row.id] = (order, DiffOutline.Cursor(file: file, hunk: hunk, atStart: atStart))
        }
        self.places = places
    }

    func file(_ id: FileDiff.ID) -> FileDiff? { files.first { $0.id == id } }

    /// Where the reader is, from the rows on screen.
    func cursor(landed: DiffOutline.Cursor?, visible: Set<String>) -> DiffOutline.Cursor? {
        let top = visible.compactMap { places[$0] }.min { $0.order < $1.order }?.cursor
        return DiffOutline.cursor(top: top, landed: landed, visible: visible)
    }
}

/// One row of the diff list. Every file's rows sit in one lazy list, so each needs an id unique
/// across all of them.
private enum DiffRow: Identifiable {
    case header(FileDiff)
    case note(id: String, text: String)
    case hunk(id: String, text: String)
    /// `digits` is the length of the longest line number in the file.
    case line(id: String, DiffLine, digits: Int)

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
                let largest = hunks.lazy.flatMap(\.lines).map { max($0.oldNumber ?? 0, $0.newNumber ?? 0) }.max() ?? 0
                let digits = max(String(largest).count, 2)
                for (h, hunk) in hunks.enumerated() {
                    rows.append(.hunk(id: "\(file.id)#\(h)", text: hunk.header))
                    for (l, line) in hunk.lines.enumerated() {
                        rows.append(.line(id: "\(file.id)#\(h).\(l)", line, digits: digits))
                    }
                }
            }
            return rows
        }
    }
}

/// Every file's diff, one after another.
private struct DiffList: View {
    let rows: [DiffRow]
    let selection: FileDiff.ID?
    /// A narrow pane has room for one column of line numbers, not two.
    let isCompact: Bool
    let visible: VisibleRows
    @Binding var jump: String?
    /// The hunk headers opened to their full text.
    @State private var expanded: Set<String> = []
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome

    var body: some View {
        let digitWidth = digitWidth
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .header(let file): FileHeader(file: file, isSelected: selection == file.id)
                        case .note(_, let text): note(text)
                        case .hunk(let id, let text): hunk(id, text)
                        case .line(_, let line, let digits):
                            LineRow(line: line, digitWidth: digitWidth, digits: digits, isCompact: isCompact)
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.bottom, 12)
                .textSelection(.enabled)
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.2) { visible.ids = Set($0) }
            // Held until there are rows: a view opened by a reveal gets the request before them.
            .onChange(of: rows.isEmpty ? nil : jump, initial: true) { _, row in
                guard let row else { return }
                jump = nil
                // After layout, so a row far down the lazy list has somewhere to scroll to.
                DispatchQueue.main.async { proxy.scrollTo(row, anchor: .top) }
            }
        }
    }

    /// The widest digit in the font the line numbers are drawn in.
    private var digitWidth: CGFloat {
        let size = (type.code.size * 0.92).rounded()
        let font = FontChoice(family: type.code.family, size: size).nsFont(monospaced: true)
        return (0...9).map { ("\($0)" as NSString).size(withAttributes: [.font: font]).width }.max() ?? size
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(chrome.caption)
            .foregroundStyle(theme[.textSecondary])
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    /// One line until clicked: the function name at its end is often longer than the pane.
    private func hunk(_ id: String, _ text: String) -> some View {
        let isExpanded = expanded.contains(id)
        return Button { expanded.formSymmetricDifference([id]) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                DisclosureChevron(isExpanded: isExpanded)
                Text(text)
                    .font(type.codeSmall)
                    .foregroundStyle(theme[.textSecondary])
                    .lineLimit(isExpanded ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.disabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(theme[.codeBackground])
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel(text)
        .accessibilityHint(isExpanded ? "Shortens it to one line" : "Shows the whole line")
    }
}

private struct FileHeader: View {
    let file: FileDiff
    /// Picked in the list, or opened from an agent's edit.
    let isSelected: Bool
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome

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
            .help(file.path)
            Spacer(minLength: 8)
            Text(file.area.title)
                .font(chrome.caption)
                .foregroundStyle(theme[.textSecondary])
                .fixedSize()
            LineCounts(additions: file.additions, deletions: file.deletions).font(chrome.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(isSelected ? theme[.accent].opacity(0.16) : theme[.cardFill])
        // A bar as well as a tint, so the picked file reads without color.
        .overlay(alignment: .leading) { if isSelected { Rectangle().fill(theme[.accent]).frame(width: 3) } }
        .overlay(alignment: .top) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isHeader, .isSelected] : .isHeader)
    }
}

/// One line of a hunk: its old and new numbers, the mark for how it changed, and the text.
private struct LineRow: View {
    let line: DiffLine
    let digitWidth: CGFloat
    let digits: Int
    let isCompact: Bool
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if isCompact {
                number(line.newNumber ?? line.oldNumber)
            } else {
                number(line.oldNumber)
                number(line.newNumber)
            }
            Text(mark)
                .foregroundStyle(markColor)
                .frame(width: digitWidth + 10)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(theme[line.kind == .noNewlineAtEnd ? .textSecondary : .textPrimary])
                .italic(line.kind == .noNewlineAtEnd)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 12)
        }
        .font(type.codeSmall)
        .padding(.vertical, 1)
        .background(background)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? " ")
            .monospacedDigit()
            .foregroundStyle(theme[.textSecondary])
            .lineLimit(1)
            .fixedSize()
            .frame(width: (CGFloat(digits) * digitWidth).rounded(.up) + 6, alignment: .trailing)
            .padding(.trailing, 4)
            .textSelection(.disabled)
    }

    private var spoken: String {
        let kind: String? = switch line.kind {
        case .added: "Added"
        case .removed: "Removed"
        case .context, .noNewlineAtEnd: nil
        }
        let number = (line.newNumber ?? line.oldNumber).map { "line \($0)" }
        return [kind, number, line.text].compactMap(\.self).joined(separator: ", ")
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
