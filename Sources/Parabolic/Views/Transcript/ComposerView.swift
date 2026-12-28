import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ParabolicKit

struct ComposerView: View {
    /// What's typed and attached; it outlives this view.
    let draft: DraftBox
    /// A turn is in flight. Sending still works and steers it.
    let isWorking: Bool
    /// Stop shows for a subagent still at work too.
    var canStop = false
    var activity = ComposerActivity(status: .idle, permitsBand: false)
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
    /// What ↑ (-1) and ↓ (1) go to from an empty box.
    var onArrow: ((Int) -> Void)?
    var folder: URL?
    /// Lets a little of what is behind the box through.
    var isOverArt = false
    let onSend: (String, [Attachment]) -> ComposerRequest?
    let onStop: () -> Void

    @FocusState private var isTyping: Bool
    @State private var isDropTarget = false
    @State private var isTextDropTarget = false
    @State private var skillOptions: (scope: SkillScope, options: [SkillOption])?
    @State private var fileIndex: (folder: URL, revision: UUID, paths: [String])?
    @State private var fileMatches: (search: MentionSearch, paths: [String])?
    @State private var isPickingModel = false
    /// The suggestion chosen with the arrows; nil highlights the first.
    @State private var highlighted: String?
    /// Escape hides the suggestions until the text changes.
    @State private var hidesSuggestions = false
    @State private var isAttaching = false
    @State private var editorHeight: CGFloat?
    /// The room above the box in its pane, which the suggestions have to fit in.
    @State private var roomAbove = CGFloat.infinity
    @Environment(AppSettings.self) private var settings
    @Environment(AgentSession.self) private var session: AgentSession?
    @Environment(CommandLibrary.self) private var commands
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome
    @Environment(\.glass) private var glass
    @Environment(\.sendKey) private var sendKey
    @Environment(\.motion) private var motion
    @Environment(\.openSettings) private var openSettings
    @Environment(\.isFocusedPane) private var isFocusedPane
    @Environment(\.paneHeight) private var paneHeight
    @Environment(\.appearsActive) private var windowIsActive
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @AllowedHighlights private var highlights

    private static let inset: CGFloat = 16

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

    private struct FileRanking: Equatable {
        let search: MentionSearch
        let revision: UUID
    }

    private var showsAttachmentCommandHint: Bool {
        guard !attachments.isEmpty, let harness else { return false }
        return commands.table.submission(text, hasAttachments: true, set: settings.commandSet, target: harness)
            == .messageWithCommand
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

    /// The prompt and its controls, inside the composer's surface.
    private func box(_ suggestions: [Suggestion], selection: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !attachments.isEmpty {
                let chips = AttachmentRow(attachments: attachments) { attachment in attachments.removeAll { $0 == attachment } }
                ViewThatFits(in: .vertical) {
                    chips
                    ScrollView { chips }
                }
                .frame(maxHeight: paneHeight < 360 ? 36 : 100)
                .padding(.horizontal, Self.inset)
            }
            ComposerTextView(text: Binding(get: { draft.text }, set: { draft.text = $0 }), height: $editorHeight,
                             // A short pane keeps most of itself for the transcript.
                             maxHeight: max(32, min(220, paneHeight * (attachments.isEmpty ? 0.3 : 0.2))),
                             font: type.transcript.nsFont(monospaced: false),
                             textColor: NSColor(theme[.textPrimary]), returnSends: sendKey == .returnKey,
                             onSend: send, onBacktab: onBacktab, onArrow: onArrow,
                             reviewRequest: attachments.isEmpty ? reviewRequest : nil,
                             onSuggestionKey: selection.map { index in { press($0, in: suggestions, at: index) } },
                             onAttach: attach, onFileDrag: { isTextDropTarget = $0 },
                             onCaret: { draft.caret = $0 }, caretRequest: draft.caretRequest,
                             initialCaret: draft.caret, handle: handle,
                             focusRequests: draft.focusRequests, wantsFocus: isFocusedPane)
                .focused($isTyping)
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
            // The text view and its line padding supply the rest of the inset.
            .padding(.horizontal, Self.inset - ComposerTextView.horizontalInset - 5)
            if showsAttachmentCommandHint {
                Text("Sending as a message with attachments")
                    .font(chrome.caption)
                    .foregroundStyle(theme[.textSecondary])
                    .padding(.horizontal, Self.inset)
            }
            ComposerControls {
                configuration
                Group {
                    if let permission { PermissionPickerButton(choice: permission) } else { Color.clear.frame(width: 0, height: 0) }
                }
                actions
            }
            // The buttons pad their own labels, so their text starts at the inset too.
            .padding(.leading, Self.inset - controlPadding)
            .padding(.trailing, Self.inset)
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    var body: some View {
        let suggestions = suggestionHeight > 0 ? suggestions : []
        let rows = suggestions.map(\.row)
        let selection = rows.firstIndex { $0.id == highlighted } ?? rows.indices.first
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let activeSearch = hidesSuggestions ? nil : mentionSearch
        let ranking = activeSearch.flatMap { search in
            fileIndex.flatMap { $0.folder == search.folder ? FileRanking(search: search, revision: $0.revision) : nil }
        }
        let refreshFolder = activeSearch?.folder
        box(suggestions, selection: selection)
            .animation(motion.ease, value: editorHeight)
            .animation(motion.ease, value: attachments)
            .background {
                let glows = isTyping && windowIsActive && highlights.glows
                let isGlass = isOverArt && glass != .solid && !reducesTransparency && contrast != .increased
                // Under the words rather than around them, where the glass would dim them.
                shape.fill(theme[.composer].opacity(isGlass ? 0.72 : 1))
                    .background { if isGlass { Color.clear.glassEffect(.regular, in: shape) } }
                    .shadow(color: theme[.accent].opacity(glows ? 0.25 : 0), radius: 12)
                    .animation(motion.ease, value: glows)
            }
            .shadow(color: .black.opacity(glass == .solid ? 0.05 : 0), radius: 10, y: 2)
            .overlay { ComposerActivityBand(activity: activity, shape: shape) }
            .overlay {
                let isDrop = isDropTarget || isTextDropTarget
                let showsFocus = isFocusedPane && windowIsActive && (reducesTransparency || contrast == .increased)
                shape.strokeBorder(theme[isDrop ? .accent : showsFocus ? .textPrimary : .cardStroke],
                                   lineWidth: isDrop || showsFocus ? 2 : 1)
                    .allowsHitTesting(false)
            }
        .dropDestination(for: URL.self) { urls, _ in attach(urls) } isTargeted: { isDropTarget = $0 }
        .fileImporter(isPresented: $isAttaching, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { attach(urls) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(paneSpace)).minY } action: { roomAbove = $0 }
        .overlay(alignment: .top) {
            // Zero height at the top edge, so the list grows up from there.
            Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                if let selection {
                    SuggestionList(rows: rows, selectedID: rows[selection].id,
                                   label: suggestionLabel, maxHeight: suggestionHeight) { row in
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
        .task(id: refreshFolder) {
            guard let refreshFolder else { return }
            let paths = await FileIndex.files(in: refreshFolder)
            guard !Task.isCancelled else { return }
            fileIndex = (refreshFolder, UUID(), paths)
        }
        .task(id: ranking) {
            guard let ranking, let fileIndex, fileIndex.revision == ranking.revision else { return }
            let search = ranking.search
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
        .padding(.top, 6)
        .padding(.bottom, paneHeight < 360 ? 8 : 14)
        .composerColumn()
    }

    private var suggestionHeight: CGFloat { paneHeight.isFinite ? max(0, roomAbove - 16) : .infinity }

    private var suggestionLabel: String {
        if mentionSearch != nil { return "Files" }
        return skillQuery?.prefix == "$" ? "Skills" : "Commands"
    }

    private var placeholderText: String {
        if let placeholder { return placeholder }
        if reviewRequest != nil, attachments.isEmpty { return "↩ to review the request, or type to steer" }
        return isWorking ? "Steer the current task" : "Message"
    }

    /// Attach, the harness and the model, which lead the controls.
    private var configuration: some View {
        HStack(spacing: 4) {
            Button { isAttaching = true } label: {
                ComposerControlLabel { Image(systemName: "paperclip") }
            }
            .buttonStyle(.plain)
            .help("Attach files")
            .accessibilityLabel("Attach files")
            if let harness {
                Group {
                    if let onSwitchHarness {
                        Button(action: onSwitchHarness) { HarnessBadge(kind: harness, isSwitchable: true) }
                            .buttonStyle(.plain)
                            .help("\(harness.displayName). Switch to \(harness.next.displayName)")
                    } else {
                        HarnessBadge(kind: harness).help(harness.displayName)
                    }
                }
            }
            if let model {
                ModelPickerButton(choice: model, isDisabled: isWorking, isPresented: $isPickingModel)
                    // The harness's name gives way first.
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
    }

    /// Keep the buttons at the trailing edge while their metadata gives way.
    private var actions: some View {
        let usage = session?.transcript.contextUsage
        let cost = usage == nil ? nil : session?.transcript.items.lastTurnCost
        let meter = ContextMeter(usage: usage, lastTurnCost: cost, compactionPlan: session?.compactionPlan)
        return HStack(spacing: Layout.iconSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Layout.iconSpacing) {
                    if usage != nil { meter }
                    Text("\(sendKey.glyph) to \(isWorking ? "steer" : "send")")
                        .font(chrome.caption)
                        .foregroundStyle(theme[.textTertiary])
                        .opacity(hasInput ? 1 : 0)
                        .accessibilityHidden(!hasInput)
                }
                if usage != nil {
                    meter
                    ContextMeter(usage: usage, lastTurnCost: cost, compactionPlan: session?.compactionPlan, showsLabel: false)
                } else {
                    // Reserve the compact meter's width so the first usage report can't wrap the row.
                    Color.clear.frame(width: ContextMeter.ringSize, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .frame(minWidth: ContextMeter.ringSize)
            actionButtons
                .fixedSize()
        }
        .lineLimit(1)
    }

    private var actionButtons: some View {
        let isEnabled = hasInput && canSend
        return HStack(spacing: Layout.iconSpacing) {
            if isWorking || canStop {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                        .foregroundStyle(theme[.textPrimary])
                        .background(theme[.cardStroke], in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Stop")
                .accessibilityLabel("Stop")
            } else {
                Color.clear.frame(width: 28, height: 28)
            }
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme[isEnabled ? .onAccent : .textTertiary])
                    .background { Circle().fill(theme.accentFill(highlights, from: .topLeading, to: .bottomTrailing)).opacity(isEnabled ? 1 : 0) }
                    .overlay(Circle().strokeBorder(theme[.cardStroke], lineWidth: isEnabled ? 0 : 1.5))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .help(blockedReason ?? (isWorking ? "Steer (\(sendKey.glyph))" : "Send (\(sendKey.glyph))"))
            .accessibilityLabel(isWorking ? "Steer" : "Send")
            .accessibilityHint(blockedReason ?? "")
        }
        .animation(motion.ease, value: isEnabled)
    }

    private func send() {
        guard hasInput, canSend else { return }
        let request = onSend(trimmed, attachments)
        if request != .keepDraft { draft.clearInput() }
        if request == .pickModel { isPickingModel = true }
        if case .openConnections(let tab) = request {
            ConnectionsRoute.set(tab, project: folder)
            openSettings()
        }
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
            guard let search = mentionSearch, search.mention == mention else { return }
            // A refresh can still show the previous list while the folder has already changed.
            guard FileManager.default.fileExists(atPath: search.folder.appending(path: path).path) else {
                if fileMatches?.search == search { fileMatches?.paths.removeAll { $0 == path } }
                if fileIndex?.folder == search.folder {
                    fileIndex?.paths.removeAll { $0 == path }
                    fileIndex?.revision = UUID()
                }
                return
            }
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

/// Which harness runs the agent, by its symbol alone where the name doesn't fit. Switchable before
/// the chat starts.
struct HarnessBadge: View {
    let kind: HarnessKind
    var isSwitchable = false
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            label(showsName: true)
            label(showsName: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.displayName)
        .onHover { if isSwitchable { isHovered = $0 } }
        .animation(motion.ease, value: isHovered)
    }

    private func label(showsName: Bool) -> some View {
        ComposerControlLabel(isHighlighted: isSwitchable && isHovered) {
            Image(systemName: kind.symbol)
            if showsName { Text(kind.displayName).lineLimit(1) }
            if isSwitchable {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(theme[.textTertiary])
            }
        }
    }
}

/// Inside a control, around its label.
private nonisolated let controlPadding: CGFloat = 6

enum ComposerControl {
    /// How far a control's words shrink before they are cut, in a pane too narrow for them.
    static let minimumScale: CGFloat = 0.7
}

/// A control under the message box: a plain label, with a background only while pointed at or open.
struct ComposerControlLabel<Content: View>: View {
    var isHighlighted = false
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 4) { content }
            .font(chrome.caption.weight(.medium))
            .foregroundStyle(theme[isHighlighted ? .textPrimary : .textSecondary])
            .padding(.horizontal, controlPadding)
            .frame(minHeight: 24)
            .background(theme[.selection].opacity(isHighlighted ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
    }
}

/// The disclosure mark of every control here that opens something.
struct ComposerDisclosure: View {
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
    }
}

/// The controls under the message box: one line while they fit, else the configuration above and the
/// permission scope with Stop and Send below it. One set of views either way, so nothing is recreated.
private nonisolated struct ComposerControls: SwiftUI.Layout {
    /// Sets the permission scope apart from the configuration.
    private let scopeSpacing: CGFloat = 16
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 400
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY), anchor: .leading,
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// The configuration, the permission scope and the actions, in that order.
    private func frames(_ width: CGFloat, _ subviews: SwiftUI.LayoutSubviews) -> [CGRect] {
        guard subviews.count == 3 else { return [] }
        let configuration = subviews[0].sizeThatFits(.unspecified)
        let permission = subviews[1].sizeThatFits(.unspecified)
        let permissionX = configuration.width + scopeSpacing
        let actionRoom = max(0, width - permissionX - permission.width - spacing)
        let actions = subviews[2].sizeThatFits(ProposedViewSize(width: actionRoom, height: nil))
        if permissionX + permission.width + spacing + actions.width <= width {
            let height = max(configuration.height, permission.height, actions.height)
            return [CGRect(x: 0, y: (height - configuration.height) / 2,
                           width: configuration.width, height: configuration.height),
                    CGRect(x: permissionX, y: (height - permission.height) / 2,
                           width: permission.width, height: permission.height),
                    CGRect(x: width - actions.width, y: (height - actions.height) / 2,
                           width: actions.width, height: actions.height)]
        }
        let first = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let compactActions = subviews[2].sizeThatFits(ProposedViewSize(width: 0, height: nil))
        // The scope's own padding is the rest of the gap.
        let scopeRoom = max(width - compactActions.width - (spacing - controlPadding), 0)
        let scope = subviews[1].sizeThatFits(ProposedViewSize(width: scopeRoom, height: nil))
        let line = max(scope.height, compactActions.height), top = first.height + 2
        return [CGRect(x: 0, y: 0, width: min(first.width, width), height: first.height),
                CGRect(x: 0, y: top + (line - scope.height) / 2, width: scope.width, height: scope.height),
                CGRect(x: width - compactActions.width, y: top + (line - compactActions.height) / 2,
                       width: compactActions.width, height: compactActions.height)]
    }
}

/// The message box's column, also that of what stacks on it.
private struct ComposerColumn: ViewModifier {
    @State private var width = Layout.columnWidth

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Layout.columnPadding(for: width))
            .frame(maxWidth: Layout.columnWidth)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

extension View {
    func composerColumn() -> some View { modifier(ComposerColumn()) }
}

extension Motion {
    /// Hover, disclosure and the message box changing height: short, and nothing under Reduce Motion.
    var ease: Animation? { reduced ? nil : .easeOut(duration: 0.15) }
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
