import SwiftUI
import AppKit
import ParabolicKit

struct ComposerView: View {
    /// A turn is in flight. Sending still works and steers it.
    let isWorking: Bool
    var harness: HarnessKind?
    var model: ModelChoice?
    var permission: PermissionChoice?
    /// Non-nil while an approval card waits. Return and Escape answer it, but only while the box
    /// is empty, so they never swallow a newline or a keystroke of a message being typed.
    var answerPending: ((ApprovalDecision) -> Void)?
    var placeholder: String?
    var canSend = true
    /// Set for a chat that has no agent yet: the harness chip then switches harness on click.
    var onSwitchHarness: (() -> Void)?
    let onSend: (String) -> ComposerRequest?
    let onStop: () -> Void

    @State private var text = ""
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

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var suggestions: [SlashSuggestion] {
        hidesSuggestions ? [] : commands.table.suggestions(for: text, set: settings.commandSet)
    }

    private var selected: SlashSuggestion? {
        let suggestions = suggestions
        return suggestions.first { $0.id == highlighted } ?? suggestions.first
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            ComposerTextView(text: $text, font: type.transcript.nsFont(monospaced: false),
                             textColor: NSColor(theme[.textPrimary]), returnSends: sendKey == .returnKey,
                             onSend: send, answerPending: answerPending,
                             onSuggestionKey: selected == nil ? nil : { press($0) }, wantsFocus: isFocusedPane)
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
                if !trimmed.isEmpty, hasRoomForHint {
                    Text("\(sendKey.glyph) to \(isWorking ? "steer" : "send")")
                        .font(type.caption)
                        .foregroundStyle(theme[.textTertiary])
                        .transition(.opacity)
                }
                actionButtons
            }
            .animation(motion.spring, value: isWorking)
            .animation(motion.spring, value: trimmed.isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .composerSurface(glass, shape: shape, theme: theme)
        // A narrow pane has room for the controls only.
        .onGeometryChange(for: Bool.self) { [size = type.transcript.size] in $0.size.width > size * 36 } action: { hasRoomForHint = $0 }
        .overlay(alignment: .top) {
            // Zero height at the top edge, so the list grows up from there.
            Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                if let selected {
                    SlashSuggestionList(suggestions: suggestions, selectedID: selected.id, onPick: run)
                        .padding(.bottom, 8)
                }
            }
        }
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

    private var placeholderText: String {
        if let placeholder { return placeholder }
        if answerPending != nil { return "↩ allow once, ⎋ deny, or steer the task (\(sendKey.glyph))" }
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
        if !isWorking || !trimmed.isEmpty {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .foregroundStyle(theme[.composer])
                    .background(theme[trimmed.isEmpty || !canSend ? .textTertiary : .accent], in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(trimmed.isEmpty || !canSend)
            .help(isWorking ? "Steer (\(sendKey.glyph))" : "Send (\(sendKey.glyph))")
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func send() {
        guard !trimmed.isEmpty, canSend else { return }
        let request = onSend(trimmed)
        text = ""
        switch request {
        case .pickModel: isPickingModel = true
        case nil: break
        }
    }

    private func run(_ suggestion: SlashSuggestion) {
        text = suggestion.name
        send()
    }

    private func press(_ key: SuggestionKey) {
        guard let selected, let index = suggestions.firstIndex(of: selected) else { return }
        switch key {
        case .up: highlighted = suggestions[max(index - 1, 0)].id
        case .down: highlighted = suggestions[min(index + 1, suggestions.count - 1)].id
        // A first match nobody chose is only filled in: `/re` would otherwise clear the conversation
        // through `/reset`.
        case .run:
            if selected.id == highlighted || selected.name.caseInsensitiveCompare(text) == .orderedSame {
                run(selected)
            } else {
                text = selected.name
            }
        case .complete: text = selected.name + " "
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

/// The keys the suggestion list takes from the message box while it's open.
enum SuggestionKey {
    case up, down, run, complete, hide

    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch event.keyCode {
        case 126: self = .up
        case 125: self = .down
        case 36, 76: self = .run
        case 48: self = .complete
        case 53: self = .hide
        default: return nil
        }
    }
}

// Interprets ⌘↩ as send, or plain ↩ when Settings says so; the other Return chords fall through to
// the text view and insert a newline, unless an approval is pending and the box is empty, when ↩
// and ⎋ answer it.
final class SendingTextView: NSTextView {
    var onSend: (() -> Void)?
    var returnSends = false
    var answerPending: ((ApprovalDecision) -> Void)?
    /// Non-nil while the suggestion list is open.
    var onSuggestionKey: ((SuggestionKey) -> Void)?
    /// In the focused pane: takes the keyboard on appearing and when its pane gains focus.
    var wantsFocus = true

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, wantsFocus { takeFocus() }
    }

    /// Unless a click put the keyboard in other text, such as a transcript selection being copied,
    /// or opened a popover, a child window that holds the keyboard itself.
    func takeFocus() {
        Task { @MainActor in
            guard let window, window.childWindows?.isEmpty ?? true else { return }
            if let other = window.firstResponder as? NSTextView, !(other is SendingTextView) { return }
            window.makeFirstResponder(self)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Key equivalents visit every view in the window; only the composer being typed in sends.
        if window?.firstResponder === self, event.modifierFlags.contains(.command), isSendKey(event) {
            onSend?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let onSuggestionKey, !hasMarkedText(), let key = SuggestionKey(event) {
            onSuggestionKey(key)
        } else if let decision = approvalDecision(for: event) {
            answerPending?(decision)
        } else if isSendKey(event) {
            onSend?()
        } else {
            super.keyDown(with: event)
        }
    }

    private func approvalDecision(for event: NSEvent) -> ApprovalDecision? {
        guard answerPending != nil, string.isEmpty, !hasMarkedText(),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return nil }
        switch event.keyCode {
        case 36, 76: return .allowOnce
        case 53: return .deny
        default: return nil
        }
    }

    private func isSendKey(_ event: NSEvent) -> Bool {
        let returnKeys: Set<UInt16> = [36, 76]
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.type == .keyDown, returnKeys.contains(event.keyCode), !hasMarkedText() else { return false }
        if flags.contains(.command) { return !flags.contains(.option) }
        return returnSends && flags.isDisjoint(with: [.shift, .option, .control])
    }
}

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let font: NSFont
    let textColor: NSColor
    let returnSends: Bool
    let onSend: () -> Void
    let answerPending: ((ApprovalDecision) -> Void)?
    var onSuggestionKey: ((SuggestionKey) -> Void)?
    var wantsFocus = true

    static let horizontalInset: CGFloat = 4
    static let verticalInset: CGFloat = 6
    private static let maxHeight: CGFloat = 220

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SendingTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onSend = onSend
        textView.answerPending = answerPending
        textView.onSuggestionKey = onSuggestionKey
        textView.wantsFocus = wantsFocus
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.returnSends = returnSends
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: Self.horizontalInset, height: Self.verticalInset)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? SendingTextView else { return }
        textView.onSend = onSend
        textView.answerPending = answerPending
        textView.onSuggestionKey = onSuggestionKey
        textView.returnSends = returnSends
        let gainedFocus = wantsFocus && !textView.wantsFocus
        textView.wantsFocus = wantsFocus
        if gainedFocus { textView.takeFocus() }
        if textView.font != font { textView.font = font }
        if textView.textColor != textColor {
            textView.textColor = textColor
            textView.insertionPointColor = textColor
        }
        if textView.string != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? NSTextView,
              let container = textView.textContainer,
              let layout = textView.textLayoutManager else { return nil }
        let width = proposal.width ?? 400
        container.size = NSSize(width: max(width - 2 * Self.horizontalInset, 1), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: layout.documentRange)
        let font = textView.font ?? font
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let content = max(layout.usageBoundsForTextContainer.height, lineHeight) + 2 * Self.verticalInset
        let overflows = content > Self.maxHeight
        if nsView.hasVerticalScroller != overflows { nsView.hasVerticalScroller = overflows }
        return CGSize(width: width, height: min(content, Self.maxHeight))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView

        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }
    }
}

#Preview("Composer") {
    VStack {
        ComposerView(isWorking: false, onSend: { _ in nil }, onStop: {})
        ComposerView(isWorking: true, onSend: { _ in nil }, onStop: {})
        ComposerView(isWorking: true, answerPending: { _ in }, onSend: { _ in nil }, onStop: {})
    }
    .environment(AppSettings())
    .environment(CommandLibrary())
    .frame(width: 700)
}
