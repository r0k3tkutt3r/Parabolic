import AppKit
import ParabolicKit
import SwiftUI

/// The user's shell in an agent's folder.
struct TerminalPane: View {
    let session: AgentSession
    @Environment(Terminals.self) private var terminals
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.isFocusedPane) private var isFocused

    var body: some View {
        BorrowedShellView(view: terminals.view(for: session), theme: theme,
                          font: type.code.nsFont(monospaced: true), isFocused: isFocused)
            .padding([.leading, .vertical], 8)
            .background(theme[.surface])
    }
}

private struct BorrowedShellView: NSViewRepresentable {
    let view: ShellView
    let theme: Theme
    let font: NSFont
    let isFocused: Bool

    func makeNSView(context: Context) -> Container { Container() }

    func updateNSView(_ container: Container, context: Context) {
        view.style(theme, font: font)
        if view.superview !== container { container.addSubview(view) }
        view.setWantsFocus(isFocused)
    }

    final class Container: NSView {
        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 0, let shell = subviews.first as? ShellView else { return }
            if shell.frame != bounds { shell.frame = bounds }
            shell.start()
        }
    }
}
