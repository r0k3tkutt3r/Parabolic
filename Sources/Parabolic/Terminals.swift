import AppKit
import ParabolicKit
import SwiftTerm
import SwiftUI

/// The agents' terminals. Each lives here rather than in its pane, so hiding one keeps its shell and
/// scrollback.
@MainActor @Observable
final class Terminals {
    @ObservationIgnored private let store: AgentStore
    /// Not observed: panes make terminals as they're drawn.
    @ObservationIgnored private var views: [AgentID: ShellView] = [:]

    init(store: AgentStore) { self.store = store }

    func view(for session: AgentSession) -> ShellView {
        if let view = views[session.id] { return view }
        let view = ShellView(folder: session.folder)
        let agent = session.id
        view.onStart = { [store] in store.shells.started($0) }
        view.onExit = { [store, weak self, weak view] in
            // The shell of a terminal that was closed and opened again isn't this one.
            if let view, self?.views[agent] === view { store.closeTerminal(of: agent) }
        }
        views[agent] = view
        return view
    }

    func end(_ agent: AgentID) {
        guard let view = views.removeValue(forKey: agent), let shell = view.shell else { return }
        Task {
            await store.shells.end(shell)
            // Kept until now, because it's the view that reaps the shell.
            withExtendedLifetime(view) {}
        }
    }
}

/// A terminal emulator running the user's login shell, which starts once the view has its size.
final class ShellView: LocalProcessTerminalView {
    var onStart: ((pid_t) -> Void)?
    var onExit: (() -> Void)?
    private(set) var shell: pid_t?
    private let folder: URL
    private var theme: Theme?
    /// The pane is the focused one, so the terminal should have the keyboard.
    private var wantsFocus = false

    init(folder: URL) {
        self.folder = folder
        super.init(frame: .zero)
        // Any program, or a file it prints, could otherwise read the clipboard. Setting it is fine.
        getTerminal().registerOscHandler(code: 52) { payload in
            guard let text = payload.split(separator: UInt8(ascii: ";"), maxSplits: 1, omittingEmptySubsequences: false).last,
                  let data = Data(base64Encoded: Data(text)), let string = String(data: data, encoding: .utf8), !string.isEmpty
            else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(string, forType: .string)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not in a nib") }

    func start() {
        guard shell == nil else { return }
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Parabolic"
        // An app opened from the Finder has none, and programs then draw in ASCII.
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        if !FileManager.default.fileExists(atPath: folder.path) { feed(text: "\(folder.path) no longer exists.\r\n") }
        let login = Shells.login
        startProcess(executable: login, environment: environment.map { "\($0.key)=\($0.value)" },
                     execName: "-" + URL(filePath: login).lastPathComponent, currentDirectory: folder.path)
        guard process.running else { return }
        shell = process.shellPid
        onStart?(process.shellPid)
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        onExit?()
    }

    /// What a program prints is as untrusted as what an agent writes.
    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = LinkPolicy.url(link) { NSWorkspace.shared.open(url) }
    }

    func style(_ theme: Theme, font: NSFont) {
        if self.font != font { self.font = font }
        guard theme != self.theme else { return }
        self.theme = theme
        applyColors()
    }

    private func applyColors() {
        guard let theme else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let resolved = { (token: ColorToken) in NSColor(theme[token]).usingColorSpace(.sRGB) ?? .textColor }
            nativeBackgroundColor = resolved(.surface)
            nativeForegroundColor = resolved(.textPrimary)
            caretColor = resolved(.accent)
            caretTextColor = resolved(.surface)
            selectedTextBackgroundColor = resolved(.accent).withAlphaComponent(0.3)
            selectedTextForegroundColor = resolved(.textPrimary)
            let plain: [ColorToken] = [.terminalBlack, .terminalRed, .terminalGreen, .terminalYellow,
                                       .terminalBlue, .terminalMagenta, .terminalCyan, .terminalWhite]
            // Bright black is what programs print hints and comments in.
            let bright = [.textTertiary] + plain.dropFirst()
            installColors((plain + bright).map { token in
                let color = resolved(token)
                return SwiftTerm.Color(red: UInt16(color.redComponent * 65535), green: UInt16(color.greenComponent * 65535),
                                       blue: UInt16(color.blueComponent * 65535))
            })
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { takeFocus() }
    }

    func setWantsFocus(_ wants: Bool) {
        let gained = wants && !wantsFocus
        wantsFocus = wants
        if gained { takeFocus() }
    }

    private func takeFocus() {
        Task { @MainActor in
            guard wantsFocus, let window, window.childWindows?.isEmpty ?? true else { return }
            window.makeFirstResponder(self)
        }
    }
}
