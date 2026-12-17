import AgentBrowser
import AppKit
import ParabolicKit
import SwiftUI

/// An agent's browser, for the user to watch and use.
struct BrowserPane: View {
    let session: AgentSession
    @Environment(AgentBrowsers.self) private var browsers
    @Environment(\.theme) private var theme

    var body: some View {
        let browser = browsers.browser(of: session)
        VStack(spacing: 0) {
            BrowserBar(browser: browser)
            ZStack {
                if browser.address == nil {
                    ContentUnavailableView("No page open", systemImage: "globe",
                                           description: Text("Pages \(session.record.name) opens show here. You can open one too."))
                } else {
                    BorrowedWebView(browser: browser, webView: browser.webView)
                    if case .failed(let reason) = browser.load { failure(reason, browser) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme[.surface])
    }

    private func failure(_ reason: String, _ browser: AgentBrowser) -> some View {
        ContentUnavailableView {
            Label("The page didn’t open", systemImage: "exclamationmark.triangle")
        } description: {
            Text(reason.prefix(1).uppercased() + reason.dropFirst())
        } actions: {
            Button("Try Again") { browser.reload() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme[.surface])
    }
}

private struct BrowserBar: View {
    let browser: AgentBrowser
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme
    @State private var typed = ""
    @State private var isRefused = false
    @FocusState private var isEditing: Bool

    private var address: String { browser.address?.absoluteString ?? "" }

    var body: some View {
        PaneBar(spacing: 4) {
            button("Back", "chevron.left") { browser.goBack() }
                .disabled(!browser.canGoBack)
            button("Forward", "chevron.right") { browser.goForward() }
                .disabled(!browser.canGoForward)
            button("Reload", "arrow.clockwise") { browser.reload() }
                .disabled(browser.address == nil)
            TextField("Address", text: $typed, prompt: Text("Enter an address"))
                .textFieldStyle(.plain)
                .accessibilityLabel("Address")
                .focused($isEditing)
                .foregroundStyle(theme[isRefused ? .statusError : .textPrimary])
                .onSubmit(open)
                .onExitCommand { typed = address; isEditing = false }
                .onChange(of: typed) { isRefused = false }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            if browser.load == .loading { ProgressView().controlSize(.small) }
            button("Open in Your Browser", "arrow.up.forward.square") {
                if let url = browser.address { openURL(url) }
            }
            .disabled(browser.address == nil)
        }
        .onChange(of: address, initial: true) { if !isEditing { typed = address } }
        .onChange(of: isEditing) { if !isEditing { typed = address } }
    }

    /// The whole square takes the click, not only the thin symbol.
    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(width: 20, height: 22)
                .contentShape(.rect)
        }
        .help(title)
    }

    private func open() {
        guard let url = WebAddress.url(typed) else {
            isRefused = true
            return
        }
        browser.open(url)
        isEditing = false
    }
}

/// Shows a browser's own web view, which goes back to its hidden window when the pane closes.
private struct BorrowedWebView: NSViewRepresentable {
    let browser: AgentBrowser
    /// Passed in so a replaced web view updates the pane.
    let webView: NSView

    func makeCoordinator() -> AgentBrowser { browser }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }

    static func dismantleNSView(_ container: NSView, coordinator: AgentBrowser) {
        coordinator.hide(from: container)
    }
}
