import SwiftUI
import AppKit
import ParabolicKit

/// The pane's message box, so a selected card can hand the keyboard and the user's typing back to it.
@MainActor
final class ComposerHandle {
    weak var textView: SendingTextView?
}

/// What the selected permission card does with the keys it holds. Equality is the session's identity,
/// as for the card responders.
struct RequestKeys: Equatable {
    var key: AgentID?
    var composer: ComposerHandle?
    var answer: @MainActor (_ row: String, ApprovalDecision) -> Void = { _, _ in }
    /// The card no longer holds the keyboard.
    var leave: @MainActor () -> Void = {}

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

extension EnvironmentValues {
    @Entry var requestKeys = RequestKeys()
}

extension View {
    /// The ring and the keyboard of the permission card chosen with Return.
    func requestKeyTarget(_ isTarget: Bool, row: String) -> some View {
        modifier(RequestKeyTarget(isTarget: isTarget, row: row))
    }
}

private struct RequestKeyTarget: ViewModifier {
    let isTarget: Bool
    let row: String
    @Environment(\.requestKeys) private var keys
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .background { if isTarget { KeyCatcher(row: row, keys: keys) } }
            .overlay {
                if isTarget {
                    // Outside the card and apart from its border, so it reads without color.
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(theme[.accent], lineWidth: 3)
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// The card's real keyboard focus: it exists only while the card is selected, and losing the keyboard
/// for any reason ends the selection.
private struct KeyCatcher: NSViewRepresentable {
    let row: String
    let keys: RequestKeys

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.row = row
        view.keys = keys
    }

    final class CatcherView: NSView {
        var row = ""
        var keys = RequestKeys()

        private static let spoken = "Permission request selected. Return allows once, Escape denies."

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .group }
        override func accessibilityLabel() -> String? { Self.spoken }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // A scrolled-away row can be torn down without resigning.
            if newWindow == nil, window != nil {
                Task { @MainActor [keys] in keys.leave() }
                handBack()
            }
            NotificationCenter.default.removeObserver(self)
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(handBack),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            Task { @MainActor in
                guard self.window === window else { return }
                if window.makeFirstResponder(self) {
                    AccessibilityNotification.Announcement(Self.spoken).post()
                } else {
                    keys.leave()
                }
            }
        }

        override func resignFirstResponder() -> Bool {
            // Later: this can run in the middle of a view update.
            Task { @MainActor [keys] in keys.leave() }
            return super.resignFirstResponder()
        }

        override func keyDown(with event: NSEvent) {
            let key: CardKey = switch event.keyCode {
            case 36, 76: .returnKey
            case 53: .escape
            case 48: .tab
            default: .other
            }
            switch CardKey.action(key, modifiers: KeyModifiers(event.modifierFlags), isRepeat: event.isARepeat) {
            // Nothing is answered out of sight.
            case .answer(let decision): if visibleRect.isEmpty { handBack() } else { keys.answer(row, decision) }
            case .leave: handBack()
            case .type: toComposer { $0.keyDown(with: event) }
            case .ignore: break
            }
        }

        @objc func paste(_ sender: Any?) {
            toComposer { $0.paste(sender) }
        }

        private func toComposer(_ deliver: (SendingTextView) -> Void) {
            guard let textView = keys.composer?.textView, window?.makeFirstResponder(textView) == true else { return }
            deliver(textView)
        }

        /// Gives the keyboard to the message box, unless another view took it or the pane lost focus.
        /// Later, because removing this view leaves the window holding the keyboard only afterwards.
        @objc private func handBack() {
            guard let window, let composer = keys.composer?.textView else { return }
            Task { @MainActor [weak self] in
                let isUnclaimed = window.firstResponder === window || (self != nil && window.firstResponder === self)
                // The pane's whole content can be going away, message box included.
                if isUnclaimed, composer.wantsFocus, composer.window === window { window.makeFirstResponder(composer) }
            }
        }
    }
}
