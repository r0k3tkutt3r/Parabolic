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
            if browser.isHoldingBack { HeldBackNotice(agent: session.record.name, browser: browser) }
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

/// Says why a button on the page did nothing.
private struct HeldBackNotice: View {
    let agent: String
    let browser: AgentBrowser
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(agent) ran a script on this page, so its dialogs, downloads and file choosers are off. Reload the page to use them.")
                .foregroundStyle(theme[.textPrimary])
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Reload") { browser.reload() }
                .controlSize(.small)
        }
        .font(chrome.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme[.cardFill])
    }
}

private struct BrowserBar: View {
    let browser: AgentBrowser
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(\.motion) private var motion
    @State private var entry = AddressEntry()
    @FocusState private var isEditing: Bool

    private var address: String { browser.address?.absoluteString ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if let message = entry.message {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(theme[.statusError])
                        .accessibilityHidden(true)
                    Text(message)
                        .foregroundStyle(theme[.textPrimary])
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(chrome.caption)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme[.errorTint].opacity(0.12))
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
        .animation(motion.spring, value: entry.isRefused)
    }

    private var bar: some View {
        PaneBar(spacing: 4) {
            button("Back", "chevron.left") { browser.goBack() }
                .disabled(!browser.canGoBack)
            button("Forward", "chevron.right") { browser.goForward() }
                .disabled(!browser.canGoForward)
            button("Reload", "arrow.clockwise") { browser.reload() }
                .disabled(browser.address == nil)
            TextField("Address", text: Binding(get: { entry.text }, set: { entry.type($0) }),
                      prompt: Text("Enter an address"))
                .textFieldStyle(.plain)
                .accessibilityLabel("Address")
                .accessibilityHint(entry.message ?? "")
                .focused($isEditing)
                .foregroundStyle(theme[.textPrimary])
                .onSubmit(open)
                .onExitCommand { entry.cancel(page: address); isEditing = false }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(theme[.cardFill], in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    if entry.isRefused {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme[.statusError], lineWidth: 1)
                    }
                }
            if browser.load == .loading { ProgressView().controlSize(.small) }
            button("Open in Your Browser", "arrow.up.forward.square") {
                if let url = browser.address { openURL(url) }
            }
            .disabled(browser.address == nil)
        }
        .onChange(of: address, initial: true) { if !isEditing { entry.follow(page: address) } }
        .onChange(of: isEditing) { if !isEditing { entry.follow(page: address) } }
    }

    /// The glyph stays small; the whole 24 pt square takes the click.
    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .help(title)
    }

    private func open() {
        guard let url = entry.submit() else { return }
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
