import SwiftUI
import AppKit
import ParabolicKit

struct ComposerView: View {
    /// What's typed and attached; it outlives this view.
    let draft: DraftBox
    /// A turn is in flight. Sending still works and steers it.
    let isWorking: Bool
    var harness: HarnessKind?
    var model: ModelChoice?
    var permission: PermissionChoice?
    /// Non-nil while a request waits. Return in an empty box shows it; nothing here answers it.
    var reviewRequest: (() -> Void)?
    var handle: ComposerHandle?
    /// Told when the text or attachments change.
    var onInput: () -> Void = {}
    var placeholder: String?
    var canSend = true
    /// Why `canSend` is false, for the send button's help and hint.
    var blockedReason: String?
    /// Set for a chat that has no agent yet: the harness chip then switches harness on click.
    var onSwitchHarness: (() -> Void)?
    /// What ⇧⇥ goes to.
    var onBacktab: (() -> Void)?
    var folder: URL?
    let onSend: (String, [Attachment]) -> ComposerRequest?
    let onStop: () -> Void

    @State private var isDropTarget = false
    @State private var isTextDropTarget = false
    @State private var skillOptions: (scope: SkillScope, options: [SkillOption])?
    @State private var fileIndex: (folder: URL, paths: [String])?
    @State private var fileMatches: (search: MentionSearch, paths: [String])?
    @State private var isPickingModel = false
    /// The suggestion chosen with the arrows; nil highlights the first.
    @State private var highlighted: String?
    /// Escape hides the suggestions until the text changes.
    @State private var hidesSuggestions = false
    @State private var hasRoomForHint = true
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.glass) private var glass
    @Environment(\.sendKey) private var sendKey
    @Environment(\.motion) private var motion
    @Environment(\.isFocusedPane) private var isFocusedPane

    private var text: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }

    private var caret: Int? { draft.caret }

    private var attachments: [Attachment] {
        get { draft.attachments }
        nonmutating set { draft.attachments = newValue }
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasInput: Bool { !trimmed.isEmpty || !attachments.isEmpty }

    private struct MentionSearch: Equatable {
        let folder: URL
        let mention: FileMention
    }

    private var mentionSearch: MentionSearch? {
        guard let folder, let caret, let mention = FileMention.typing(in: text, caret: caret) else { return nil }
        return MentionSearch(folder: folder, mention: mention)
    }

    private struct SkillScope: Equatable {
        let defaults: HarnessKind
        let folder: URL
    }

    private struct SkillQuery {
        let prefix: Character
        let typed: Substring
        let range: Range<String.Index>
    }

    private var skillScope: SkillScope {
        SkillScope(defaults: settings.commandSet,
                   folder: folder ?? FileManager.default.homeDirectoryForCurrentUser)
    }

    private var skillQuery: SkillQuery? {
        switch settings.commandSet {
        case .claude:
            guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return nil }
            return SkillQuery(prefix: "/", typed: text.dropFirst(), range: text.startIndex..<text.endIndex)
        case .codex:
            guard let caret, caret <= text.utf16.count,
                  let end = String.Index(text.utf16.index(text.utf16.startIndex, offsetBy: caret), within: text)
            else { return nil }
            let start = text[..<end].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
            let token = text[start..<end]
            guard token.first == "$" else { return nil }
            let tokenEnd = text[end...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            return SkillQuery(prefix: "$", typed: token.dropFirst(), range: start..<tokenEnd)
        }
    }

    private enum Suggestion {
        case command(SlashSuggestion)
        case skill(SkillOption, SkillQuery)
        case file(String, FileMention)

        var row: SuggestionRow {
            switch self {
            case .command(let command):
                return SuggestionRow(id: command.id, title: command.name, detail: command.summary)
            case .skill(let option, let query):
                let name = String(query.prefix) + option.name
                return SuggestionRow(id: name, title: name, detail: option.summary)
            case .file(let path, _):
                return SuggestionRow(id: path, title: (path as NSString).lastPathComponent,
                              detail: (path as NSString).deletingLastPathComponent)
            }
        }
    }

    private var suggestions: [Suggestion] {
        guard !hidesSuggestions else { return [] }
        if let search = mentionSearch {
            guard let fileMatches, fileMatches.search == search else { return [] }
            return fileMatches.paths.map { .file($0, search.mention) }
        }
        let slash = attachments.isEmpty ? commands.table.suggestions(for: text, set: settings.commandSet) : []
        let commandRows = slash.map(Suggestion.command)
        guard let query = skillQuery, let skillOptions, skillOptions.scope == skillScope else { return commandRows }
        var seen = Set(slash.map { $0.id.lowercased() })
        let typed = query.typed.lowercased()
        let skillRows: [Suggestion] = skillOptions.options.compactMap { option in
            let name = option.name.lowercased()
            guard !name.isEmpty, typed.isEmpty || name.contains(typed),
                  seen.insert(String(query.prefix) + name).inserted else { return nil }
            return .skill(option, query)
        }
        return commandRows + skillRows
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let suggestions = suggestions
        let rows = suggestions.map(\.row)
        let selection = rows.firstIndex { $0.id == highlighted } ?? rows.indices.first
        VStack(alignment: .leading, spacing: 4) {
            if !attachments.isEmpty {
                AttachmentRow(attachments: attachments) { attachment in attachments.removeAll { $0 == attachment } }
                    .padding(.horizontal, ComposerTextView.horizontalInset)
            }
            ComposerTextView(text: Binding(get: { draft.text }, set: { draft.text = $0 }), font: type.transcript.nsFont(monospaced: false),
                             textColor: NSColor(theme[.textPrimary]), returnSends: sendKey == .returnKey,
                             onSend: send, onBacktab: onBacktab, reviewRequest: attachments.isEmpty ? reviewRequest : nil,
                             onSuggestionKey: selection.map { index in { press($0, in: suggestions, at: index) } },
                             onAttach: attach, onFileDrag: { isTextDropTarget = $0 },
                             onCaret: { draft.caret = $0 }, caretRequest: draft.caretRequest,
                             initialCaret: draft.caret, handle: handle,
                             focusRequests: draft.focusRequests, wantsFocus: isFocusedPane)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholderText)
                            .font(type.body)
                            .foregroundStyle(theme[.textTertiary])
                            .padding(.leading, ComposerTextView.horizontalInset + 5)
                            .padding(.top, ComposerTextView.verticalInset)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    if let harness {
                        if let onSwitchHarness {
                            Button(action: onSwitchHarness) { HarnessBadge(kind: harness, isSwitchable: true) }
                                .buttonStyle(.plain)
                                .help("Switch to \(harness.next.displayName)")
                        } else {
                            HarnessBadge(kind: harness)
                        }
                    }
                    if let model { ModelPickerButton(choice: model, isDisabled: isWorking, isPresented: $isPickingModel) }
                    if let permission { PermissionPickerButton(choice: permission) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if hasInput, hasRoomForHint {
                    Text("\(sendKey.glyph) to \(isWorking ? "steer" : "send")")
                        .font(type.caption)
                        .foregroundStyle(theme[.textTertiary])
                        .transition(.opacity)
                }
                actionButtons
            }
            .animation(motion.spring, value: isWorking)
            .animation(motion.spring, value: hasInput)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .composerSurface(glass, shape: shape, theme: theme)
        .overlay {
            shape.strokeBorder(theme[.accent], lineWidth: 2)
                .opacity(isDropTarget || isTextDropTarget ? 1 : 0)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in attach(urls) } isTargeted: { isDropTarget = $0 }
        // A narrow pane has room for the controls only.
        .onGeometryChange(for: Bool.self) { [size = type.transcript.size] in $0.size.width > size * 36 } action: { hasRoomForHint = $0 }
        .overlay(alignment: .top) {
            // Zero height at the top edge, so the list grows up from there.
            Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                if let selection {
                    SuggestionList(rows: rows, selectedID: rows[selection].id,
                                   label: suggestionLabel) { row in
                        if let index = rows.firstIndex(where: { $0.id == row.id }) { pick(suggestions[index]) }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .task(id: skillQuery == nil ? nil : skillScope) {
            let scope = skillScope
            guard skillQuery != nil, skillOptions?.scope != scope else { return }
            let options = await SkillCatalog.options(for: scope.defaults, in: scope.folder)
            guard !Task.isCancelled else { return }
            skillOptions = (scope, options)
        }
        .task(id: folder) {
            fileIndex = nil
            guard let folder else { return }
            let paths = await FileIndex.files(in: folder)
            guard !Task.isCancelled else { return }
            fileIndex = (folder, paths)
        }
        .task(id: mentionSearch.flatMap { fileIndex?.folder == $0.folder ? $0 : nil }) {
            guard let search = mentionSearch, let fileIndex, fileIndex.folder == search.folder else { return }
            let paths = await Self.rank(search.mention.query, in: fileIndex.paths)
            guard !Task.isCancelled else { return }
            fileMatches = (search, paths)
        }
        .onChange(of: mentionSearch) {
            highlighted = nil
            hidesSuggestions = false
        }
        .onChange(of: draft.input) { onInput() }
        .onChange(of: text) {
            highlighted = nil
            hidesSuggestions = false
        }
        .padding(.horizontal, Layout.columnPadding - 8)
        .padding(.bottom, 14)
        .padding(.top, 6)
        .frame(maxWidth: Layout.columnWidth)
        .frame(maxWidth: .infinity)
    }

    private var suggestionLabel: String {
        if mentionSearch != nil { return "Files" }
        return skillQuery?.prefix == "$" ? "Skills" : "Commands"
    }

    private var placeholderText: String {
        if let placeholder { return placeholder }
        if reviewRequest != nil, attachments.isEmpty { return "↩ to review the request, or type to steer" }
        return isWorking ? "Steer the current task" : "Message"
    }

    @ViewBuilder private var actionButtons: some View {
        if isWorking {
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme[.textPrimary])
                    .background(theme[.cardStroke], in: Circle())
            }
            .buttonStyle(.plain)
            .help("Stop")
            .transition(.scale.combined(with: .opacity))
        }
        if !isWorking || hasInput {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme[.composer])
                    .background(theme[!hasInput || !canSend ? .textTertiary : .accent], in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!hasInput || !canSend)
            .help(blockedReason ?? (isWorking ? "Steer (\(sendKey.glyph))" : "Send (\(sendKey.glyph))"))
            .accessibilityHint(blockedReason ?? "")
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func send() {
        guard hasInput, canSend else { return }
        let request = onSend(trimmed, attachments)
        if request != .keepDraft { draft.clearInput() }
        if request == .pickModel { isPickingModel = true }
    }

    @discardableResult
    private func attach(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL).map { Attachment(url: $0.standardizedFileURL) }
        for file in files where !attachments.contains(where: { $0.url == file.url }) {
            attachments.append(file)
        }
        return !files.isEmpty
    }

    @concurrent
    private static func rank(_ query: String, in paths: [String]) async -> [String] {
        FuzzyMatch.rank(query, in: paths)
    }

    private func pick(_ suggestion: Suggestion) {
        switch suggestion {
        case .command(let command):
            text = command.name
            send()
        case .skill(let option, let query):
            let name = String(query.prefix) + option.name
            let space = query.range.upperBound == text.endIndex ? " " : ""
            let offset = text[..<query.range.lowerBound].utf16.count + name.utf16.count + 1
            var updated = text
            updated.replaceSubrange(query.range, with: name + space)
            insert(updated, at: offset)
        case .file(let path, let mention):
            let insertion = mention.inserting(path, into: text)
            insert(insertion.text, at: insertion.caret)
        }
    }

    private func insert(_ updated: String, at offset: Int) {
        text = updated
        draft.moveCaret(to: offset)
    }

    private func press(_ key: SuggestionKey, in suggestions: [Suggestion], at index: Int) {
        let selected = suggestions[index]
        switch key {
        case .up: highlighted = suggestions[max(index - 1, 0)].row.id
        case .down: highlighted = suggestions[min(index + 1, suggestions.count - 1)].row.id
        case .run:
            // Fill an unselected partial command first, so /re cannot reset a session by accident.
            if case .command(let command) = selected, command.id != highlighted,
               command.name.caseInsensitiveCompare(text) != .orderedSame {
                text = command.name
            } else {
                pick(selected)
            }
        case .complete:
            if case .command(let command) = selected { text = command.name + " " }
            else { pick(selected) }
        case .hide: hidesSuggestions = true
        }
    }
}

/// Which harness runs the agent: a display label only.
struct HarnessBadge: View {
    let kind: HarnessKind
    var isSwitchable = false
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(spacing: 5) {
            Label(kind.displayName, systemImage: kind.symbol)
            if isSwitchable {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(theme[.textTertiary])
            }
        }
        .font(type.caption.weight(.medium))
        .foregroundStyle(theme[isSwitchable && isHovered ? .textPrimary : .textSecondary])
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(theme[isSwitchable && isHovered ? .userBubble : .cardFill], in: Capsule())
        .overlay(Capsule().strokeBorder(theme[.cardStroke]))
        .contentShape(Capsule())
        .onHover { if isSwitchable { isHovered = $0 } }
    }
}

private extension View {
    @ViewBuilder
    func composerSurface(_ glass: GlassStyle, shape: some Shape, theme: Theme) -> some View {
        switch glass {
        case .regular: glassEffect(.regular, in: shape)
        case .clear: glassEffect(.clear, in: shape)
        case .solid:
            background(theme[.composer], in: shape)
                .overlay(shape.stroke(theme[.cardStroke]))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        }
    }
}

#Preview("Composer") {
    VStack {
        ComposerView(draft: DraftBox(), isWorking: false, onSend: { _, _ in nil }, onStop: {})
        ComposerView(draft: DraftBox(), isWorking: true, onSend: { _, _ in nil }, onStop: {})
        ComposerView(draft: DraftBox(), isWorking: true, reviewRequest: {}, onSend: { _, _ in nil }, onStop: {})
    }
    .environment(AppSettings())
    .environment(CommandLibrary())
    .frame(width: 700)
}
