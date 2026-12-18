import SwiftUI
import AppKit
import ParabolicKit

struct CaretRequest: Equatable {
    let id = UUID()
    let offset: Int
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
    var onAttach: (([URL]) -> Bool)?
    var onFileDrag: ((Bool) -> Void)?
    var onWidthChange: (() -> Void)?
    var returnSends = false
    var answerPending: ((ApprovalDecision) -> Void)?
    /// Non-nil while the suggestion list is open.
    var onSuggestionKey: ((SuggestionKey) -> Void)?
    /// In the focused pane: takes the keyboard on appearing and when its pane gains focus.
    var wantsFocus = true

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if frame.width != oldWidth { onWidthChange?() }
    }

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

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(in: sender.draggingPasteboard).isEmpty else { return super.draggingEntered(sender) }
        onFileDrag?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileURLs(in: sender.draggingPasteboard).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onFileDrag?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !fileURLs(in: sender.draggingPasteboard).isEmpty || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { onFileDrag?(false) }
        let urls = fileURLs(in: sender.draggingPasteboard)
        if !urls.isEmpty, onAttach?(urls) == true { return true }
        return super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        let urls = fileURLs(in: board)
        if !urls.isEmpty, onAttach?(urls) == true { return }
        if board.string(forType: .string) == nil, let image = NSImage(pasteboard: board),
           let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
           let png = bitmap.representation(using: .png, properties: [:]) {
            let folder = AgentStore.defaultRoot.appending(path: "attachments", directoryHint: .isDirectory)
            let file = folder.appending(path: UUID().uuidString + ".png", directoryHint: .notDirectory)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try png.write(to: file, options: .atomic)
                if onAttach?([file]) == true { return }
            } catch {
                NSSound.beep()
                return
            }
        }
        super.paste(sender)
    }

    private func fileURLs(in board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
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
    @State private var measuredHeight: CGFloat?
    let font: NSFont
    let textColor: NSColor
    let returnSends: Bool
    let onSend: () -> Void
    let answerPending: ((ApprovalDecision) -> Void)?
    var onSuggestionKey: ((SuggestionKey) -> Void)?
    let onAttach: ([URL]) -> Bool
    let onFileDrag: (Bool) -> Void
    let onCaret: (Int?) -> Void
    var caretRequest: CaretRequest?
    var focusRequests = 0
    var wantsFocus = true

    static let horizontalInset: CGFloat = 4
    static let verticalInset: CGFloat = 6
    private static let maxHeight: CGFloat = 220

    private var minimumHeight: CGFloat {
        ceil(font.ascender - font.descender + font.leading) + 2 * Self.verticalInset
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SendingTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onSend = onSend
        textView.onAttach = onAttach
        textView.onFileDrag = onFileDrag
        textView.answerPending = answerPending
        textView.onSuggestionKey = onSuggestionKey
        textView.wantsFocus = wantsFocus
        textView.font = font
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.returnSends = returnSends
        textView.isRichText = false
        textView.registerForDraggedTypes([.fileURL])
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
        // Keep the wrapping width stable when the scrollbar appears or disappears.
        scrollView.scrollerStyle = .overlay
        let coordinator = context.coordinator
        textView.onWidthChange = { [weak coordinator, weak textView] in
            if let textView { coordinator?.scheduleHeightUpdate(for: textView) }
        }
        coordinator.scheduleHeightUpdate(for: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let requestsFocus = coordinator.parent.focusRequests != focusRequests
        coordinator.parent = self
        guard let textView = scrollView.documentView as? SendingTextView else { return }
        textView.onSend = onSend
        textView.onAttach = onAttach
        textView.onFileDrag = onFileDrag
        textView.answerPending = answerPending
        textView.onSuggestionKey = onSuggestionKey
        textView.returnSends = returnSends
        let gainedFocus = wantsFocus && !textView.wantsFocus
        textView.wantsFocus = wantsFocus
        if gainedFocus || requestsFocus { textView.takeFocus() }
        if textView.font != font {
            textView.font = font
            coordinator.scheduleHeightUpdate(for: textView)
        }
        if textView.textColor != textColor {
            textView.textColor = textColor
            textView.insertionPointColor = textColor
        }
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        let request = caretRequest.flatMap { $0.id == coordinator.appliedCaretID ? nil : $0 }
        if textView.string != text || request != nil {
            if textView.string != text {
                textView.string = text
                coordinator.scheduleHeightUpdate(for: textView)
            }
            let length = (text as NSString).length
            let offset = min(request?.offset ?? length, length)
            textView.setSelectedRange(NSRange(location: offset, length: 0))
            coordinator.appliedCaretID = request?.id ?? coordinator.appliedCaretID
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 400
        return CGSize(width: width, height: measuredHeight ?? min(minimumHeight, Self.maxHeight))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        var isUpdating = false
        var appliedCaretID: UUID?
        private var heightUpdateScheduled = false

        init(_ parent: ComposerTextView) { self.parent = parent }

        func scheduleHeightUpdate(for textView: NSTextView) {
            guard !heightUpdateScheduled else { return }
            heightUpdateScheduled = true
            Task { @MainActor [weak self, weak textView] in
                guard let self else { return }
                heightUpdateScheduled = false
                guard let textView, let scrollView = textView.enclosingScrollView,
                      let layout = textView.textLayoutManager,
                      textView.frame.width > 0 else { return }

                var contentHeight = parent.minimumHeight
                layout.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
                    let bottom = fragment.layoutFragmentFrame.maxY + 2 * ComposerTextView.verticalInset
                    contentHeight = max(contentHeight, ceil(bottom))
                    return contentHeight <= ComposerTextView.maxHeight
                }
                let overflows = contentHeight > ComposerTextView.maxHeight
                if scrollView.hasVerticalScroller != overflows { scrollView.hasVerticalScroller = overflows }
                let height = min(contentHeight, ComposerTextView.maxHeight)
                if parent.measuredHeight != height { parent.measuredHeight = height }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating, let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            reportCaret(in: textView)
            scheduleHeightUpdate(for: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating, let textView = notification.object as? NSTextView,
                  textView.string == parent.text else { return }
            reportCaret(in: textView)
        }

        private func reportCaret(in textView: NSTextView) {
            let range = textView.selectedRange()
            parent.onCaret(range.length == 0 && range.location != NSNotFound ? range.location : nil)
        }
    }
}
