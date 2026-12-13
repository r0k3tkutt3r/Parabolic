import SwiftUI
import AppKit

struct ComposerView: View {
    let isWorking: Bool
    let onSend: (String) -> Void
    let onStop: () -> Void

    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ComposerTextView(text: $text, onSend: send)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(isWorking ? "Working…" : "Message  (⌘↩ to send)")
                            .foregroundStyle(.tertiary)
                            .padding(.leading, ComposerTextView.horizontalInset + 5)
                            .padding(.top, ComposerTextView.verticalInset)
                            .allowsHitTesting(false)
                    }
                }
            actionButton
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
        .padding(.horizontal, Layout.columnPadding)
        .padding(.bottom, 16)
        .padding(.top, 8)
        .frame(maxWidth: Layout.columnWidth)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var actionButton: some View {
        if isWorking {
            Button(action: onStop) {
                Image(systemName: "stop.circle.fill").font(.title)
            }
            .help("Stop")
        } else {
            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill").font(.title)
            }
            .disabled(trimmed.isEmpty)
            .help("Send (⌘↩)")
        }
    }

    private func send() {
        guard !isWorking, !trimmed.isEmpty else { return }
        onSend(trimmed)
        text = ""
    }
}

// Interprets ⌘↩ as send; ↩ and ⌥↩ fall through to the text view and insert a newline.
final class SendingTextView: NSTextView {
    var onSend: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        Task { @MainActor in self.window?.makeFirstResponder(self) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isSendKey(event) {
            onSend?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isSendKey(event) {
            onSend?()
        } else {
            super.keyDown(with: event)
        }
    }

    private func isSendKey(_ event: NSEvent) -> Bool {
        let returnKeys: Set<UInt16> = [36, 76]
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.type == .keyDown && returnKeys.contains(event.keyCode)
            && flags.contains(.command) && !flags.contains(.option) && !hasMarkedText()
    }
}

struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let onSend: () -> Void

    static let horizontalInset: CGFloat = 4
    static let verticalInset: CGFloat = 6
    private static let maxHeight: CGFloat = 220
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize + 1)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SendingTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onSend = onSend
        textView.font = Self.font
        textView.textColor = .textColor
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
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? SendingTextView else { return }
        textView.onSend = onSend
        if textView.string != text { textView.string = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? NSTextView,
              let container = textView.textContainer,
              let layout = textView.textLayoutManager else { return nil }
        let width = proposal.width ?? 400
        container.size = NSSize(width: max(width - 2 * Self.horizontalInset, 1), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: layout.documentRange)
        let lineHeight = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
        let content = max(layout.usageBoundsForTextContainer.height, lineHeight)
        return CGSize(width: width, height: min(content + 2 * Self.verticalInset, Self.maxHeight))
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
        ComposerView(isWorking: false, onSend: { _ in }, onStop: {})
        ComposerView(isWorking: true, onSend: { _ in }, onStop: {})
    }
    .frame(width: 700)
}
