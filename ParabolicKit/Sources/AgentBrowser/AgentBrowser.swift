import AppKit
import Observation
import ParabolicKit
import WebKit

/// One agent's browser: a web view with cookies and logins of its own, which works the same whether
/// or not the user has it on screen.
@Observable
public final class AgentBrowser: NSObject {
    public enum Load: Equatable {
        case idle, loading
        case failed(String)
    }

    /// How long to wait for a page or a script. Together, what one call can wait for stays under a
    /// minute: after that a CLI may give up on it and do it again.
    struct Patience {
        var page = Duration.seconds(30)
        /// For a page to finish before and after doing something on it.
        var settling = Duration.seconds(10)
        /// For a page to show that it's still alive, once a script has run out of time.
        var probe = Duration.seconds(2)
        var script = Duration.seconds(20)
        /// After a click, before deciding that it leads to no page.
        var click = Duration.milliseconds(250)
    }

    static let hiddenSize = NSSize(width: 1280, height: 800)
    static let maxText = 50_000

    /// Replaced only when a script hangs the page for good.
    public private(set) var webView: WKWebView
    /// The page shown, or the one asked for when it didn't load.
    public private(set) var address: URL?
    public private(set) var title = ""
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    public private(set) var load = Load.idle

    @ObservationIgnored private let agent: AgentID
    @ObservationIgnored private let store: WKWebsiteDataStore
    @ObservationIgnored private let patience: Patience
    @ObservationIgnored private let addressChanged: (URL) -> Void
    /// Holds the web view while no pane does.
    @ObservationIgnored private let backstage = Backstage(size: hiddenSize)
    @ObservationIgnored private var navigation: WKNavigation?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// The view still shows the page before the one that is loading.
    @ObservationIgnored private var isAwaitingPage = false
    /// Set when a script blocks the page, which may never answer again.
    @ObservationIgnored private var isHung = false
    /// What the page tried since the last action and couldn't have, for the agent to know.
    @ObservationIgnored private var refusals: [String] = []
    /// The last load ended in one of them.
    @ObservationIgnored private var wasRefused = false
    private static let world = WKContentWorld.world(name: "Parabolic")

    /// `restoring` is the page it was on when Parabolic last quit.
    public convenience init(agent: AgentID, restoring address: URL?, addressChanged: @escaping (URL) -> Void) {
        self.init(agent: agent, store: WKWebsiteDataStore(forIdentifier: agent.raw), restoring: address,
                  patience: Patience(), addressChanged: addressChanged)
    }

    init(agent: AgentID, store: WKWebsiteDataStore, restoring address: URL? = nil, patience: Patience = Patience(),
         addressChanged: @escaping (URL) -> Void = { _ in }) {
        self.agent = agent
        self.store = store
        self.patience = patience
        self.addressChanged = addressChanged
        webView = Self.makeWebView(store)
        super.init()
        adopt(webView)
        if let address { open(address) }
    }

    private static func makeWebView(_ store: WKWebsiteDataStore) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        // Sites turn away a WebKit that doesn't say it's Safari.
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        return WKWebView(frame: NSRect(origin: .zero, size: hiddenSize), configuration: configuration)
    }

    private func adopt(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        backstage.hold(view)
        observations = [
            view.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageChanged() } },
            view.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageChanged() } },
            view.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageChanged() } },
            view.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageChanged() } },
        ]
    }

    private func pageChanged() {
        title = webView.title ?? ""
        canGoBack = webView.canGoBack || (isFailed && webView.url != nil)
        canGoForward = webView.canGoForward
        // A failed load takes the view's address back to the page before; keep the one that failed.
        if isFailed { return }
        if let url = webView.url, ["http", "https"].contains(url.scheme) { moved(to: url) }
    }

    private var isFailed: Bool { if case .failed = load { true } else { false } }

    private func moved(to url: URL) {
        guard address != url else { return }
        address = url
        addressChanged(url)
    }

    // MARK: For the user's pane

    /// Past the cache: an agent opens a page again to see what it just changed.
    public func open(_ url: URL) {
        if isHung { replaceWebView() }
        load = .loading
        isAwaitingPage = true
        wasRefused = false
        moved(to: url)
        navigation = webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60))
    }

    public func reload() {
        if load == .idle, !isHung, webView.url != nil { webView.reloadFromOrigin() } else if let address { open(address) }
    }

    /// After a page that didn't open, back is the one before it, which is still there.
    public func goBack() {
        guard isFailed, webView.url != nil else {
            webView.goBack()
            return
        }
        load = .idle
        pageChanged()
    }
    public func goForward() { webView.goForward() }

    /// Takes the web view back from a pane that is going away, unless another has it already.
    public func hide(from container: NSView) {
        if webView.superview === container { backstage.hold(webView) }
    }

    /// Ends the page. The browser is of no use afterwards.
    public func close() {
        observations = []
        webView.stopLoading()
        webView.removeFromSuperview()
        backstage.close()
        try? FileManager.default.removeItem(at: BrowserAction.screenshots(of: agent))
    }

    private func replaceWebView() {
        let hung = webView
        hung.stopLoading()
        hung.navigationDelegate = nil
        hung.uiDelegate = nil
        webView = Self.makeWebView(store)
        adopt(webView)
        // A pane showing it takes the new one when it next updates.
        hung.removeFromSuperview()
        // The script would keep a core busy until Parabolic quits, and nothing public ends it.
        if let process = Self.contentProcess(of: hung) { kill(process, SIGKILL) }
        isHung = false
        navigation = nil
    }

    /// The process a page runs in, from a private property; nil should WebKit ever drop it.
    static func contentProcess(of view: WKWebView) -> pid_t? {
        guard view.responds(to: Selector(("_webProcessIdentifier"))),
              let process = view.value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 else { return nil }
        return process
    }

    // MARK: For the agent

    /// Does what the agent asked and returns what to tell it.
    public func perform(_ action: BrowserAction) async throws(BridgeError) -> String {
        refusals = []
        if case .navigate(let url) = action {
            open(url)
            await settle(for: patience.page)
            if wasRefused, let refusal = refusals.last { throw BridgeError(refusal) }
            return try outcome("Opened")
        }
        guard address != nil else { throw BridgeError("No page is open in your browser. Open one with browser_navigate.") }
        await settle(for: patience.settling)
        if case .failed(let reason) = load { throw BridgeError(failure(reason)) }
        guard !isAwaitingPage else { throw BridgeError("\(address?.absoluteString ?? "The page") hasn't answered yet. Try again in a moment.") }
        guard !isHung else { throw BridgeError("The page stopped responding. Open it again with browser_navigate.") }
        switch action {
        case .navigate: return ""
        case .read:
            return clipped("\(page)\n\n\(try await library("return parabolic.read()"))")
        case .snapshot:
            let elements = try await library("return parabolic.snapshot()")
            return "\(page)\n\n\(elements.isEmpty ? "Nothing on this page can be clicked or typed into." : elements)"
        case .click(let ref):
            return try await act { () async throws(BridgeError) in
                try await library("return parabolic.click(ref)", ["ref": ref])
            }
        case .type(let ref, let text):
            return try await act { () async throws(BridgeError) in
                try await library("return parabolic.type(ref, text)", ["ref": ref, "text": text])
            }
        case .eval(let js):
            return clipped(try await act { () async throws(BridgeError) in try await evaluate(js) })
        case .screenshot:
            return try await screenshot()
        }
    }

    /// Runs something that may lead to another page, and waits for that page.
    private func act(_ body: () async throws(BridgeError) -> String) async throws(BridgeError) -> String {
        let before = webView.url, loading = navigation
        let result = try await body()
        try? await Task.sleep(for: patience.click)
        await settle(for: patience.settling)
        guard webView.url != before || navigation !== loading else { return result + notes }
        return "\(result)\n\(try outcome("Now on"))"
    }

    private var page: String { "\(title.isEmpty ? "Untitled page" : title)\n\(address?.absoluteString ?? "")" }

    private func outcome(_ verb: String) throws(BridgeError) -> String {
        if case .failed(let reason) = load { throw BridgeError(failure(reason)) }
        if isAwaitingPage { return "\(address?.absoluteString ?? "The page") hasn't answered yet. It's still loading." + notes }
        return "\(verb) \(address?.absoluteString ?? ""), titled \"\(title)\"."
            + (load == .loading ? " It's still loading." : "") + notes
    }

    private func failure(_ reason: String) -> String {
        "\(address?.absoluteString ?? "The page") didn't open: \(reason)" + (reason.hasSuffix(".") ? "" : ".")
    }

    private var notes: String { refusals.map { "\n\($0)" }.joined() }

    private func dismissed(_ dialog: String) {
        refusals.append("The page showed a dialog, which was dismissed: \"\(dialog)\"")
    }

    private func clipped(_ text: String) -> String {
        text.count <= Self.maxText ? text
            : "\(text.prefix(Self.maxText))\n\n[\(text.count - Self.maxText) more characters. browser_eval can read a part of the page.]"
    }

    /// Waits for the page to finish loading.
    private func settle(for patience: Duration) async {
        let deadline = ContinuousClock.now + patience
        while load == .loading, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(30))
        }
        // The view can hear of a new title only after it says the page finished.
        if load == .idle, !isHung, let current = try? await run("return document.title", in: Self.world) { title = current }
    }

    private func library(_ call: String, _ arguments: [String: Any] = [:]) async throws(BridgeError) -> String {
        try await run(PageScript.library + call, arguments, in: Self.world)
    }

    private func evaluate(_ js: String) async throws(BridgeError) -> String {
        var js = js.trimmingCharacters(in: .whitespacesAndNewlines)
        while js.hasSuffix(";") { js = String(js.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        // Making the function parses the script without running it.
        let parses = try? await run("return 'yes'; (async () => (\(js)\n))", in: .page)
        return try await run(PageScript.evaluation(of: js, isExpression: parses == "yes"), in: .page)
    }

    /// Runs a function body in the page. One that never finishes must not keep the agent waiting forever.
    private func run(_ body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld) async throws(BridgeError) -> String {
        if let result = await result(of: body, arguments, in: world, within: patience.script) { return try result.get() }
        let limit = "The script didn't finish within \(patience.script.components.seconds) seconds."
        // It may only be waiting for something; the page is lost only if nothing else runs either.
        if await result(of: "return ''", in: Self.world, within: patience.probe) != nil { throw BridgeError(limit) }
        isHung = true
        throw BridgeError(limit + " The page stopped responding. Open it again with browser_navigate.")
    }

    /// nil when time runs out.
    private func result(of body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld,
                        within limit: Duration) async -> Result<String, BridgeError>? {
        let view = webView
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Result<String, BridgeError>?, Never>? = continuation
            var timeout: Task<Void, Never>?
            func finish(_ result: Result<String, BridgeError>?) {
                waiting?.resume(returning: result)
                waiting = nil
                timeout?.cancel()
            }
            view.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { outcome in
                switch outcome {
                case .success(let value): finish(.success(value as? String ?? ""))
                case .failure(let error): finish(.failure(BridgeError(Self.describe(error))))
                }
            }
            timeout = Task {
                try? await Task.sleep(for: limit)
                finish(nil)
            }
        }
    }

    private static func describe(_ error: any Error) -> String {
        let details = (error as NSError).userInfo
        guard let message = details["WKJavaScriptExceptionMessage"] as? String else { return error.localizedDescription }
        return message.hasPrefix("Error: ") ? String(message.dropFirst(7)) : message
    }

    private func screenshot() async throws(BridgeError) -> String {
        do {
            let image = try await webView.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let folder = BrowserAction.screenshots(of: agent)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "\(Int(Date.now.timeIntervalSince1970 * 1000)).png")
            try png.write(to: file)
            return file.path
        } catch {
            throw BridgeError("The screenshot failed: \(error.localizedDescription)")
        }
    }
}

extension AgentBrowser: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
        load = .loading
        isAwaitingPage = true
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isAwaitingPage = false
        pageChanged()
    }

    /// Only pages: WebKit hands other links to the app they belong to, which nobody asked for.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data", "javascript"].contains(scheme) { return .allow }
        refusals.append("This browser doesn't open \(scheme): links.")
        return .cancel
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.canShowMIMEType { return .allow }
        refusals.append("\(response.response.url?.absoluteString ?? "That") is a file to download, which this browser can't do.")
        return .cancel
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation else { return }
        load = .idle
        pageChanged()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(navigation, error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failed(navigation, error)
    }

    private func failed(_ navigation: WKNavigation?, _ error: any Error) {
        // One that a newer page replaced has nothing left to say.
        guard navigation === self.navigation else { return }
        isAwaitingPage = false
        let error = error as NSError
        let isCancelled = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
        let isRefused = error.domain == "WebKitErrorDomain" && error.code == 102
        wasRefused = isRefused
        if isCancelled || isRefused, webView.url != nil {
            // The page before it is still there.
            load = .idle
        } else {
            if let asked = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL { moved(to: asked) }
            load = .failed(isRefused ? "it isn't a page." : error.localizedDescription)
        }
        pageChanged()
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isAwaitingPage = false
        load = .failed("the page crashed.")
    }
}

extension AgentBrowser: WKUIDelegate {
    /// A link that wants a new window opens here instead: an agent has one page.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A blank one, to be filled in by a script, would only replace the page with nothing.
        if ["http", "https"].contains(action.request.url?.scheme?.lowercased()) { webView.load(action.request) }
        return nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        dismissed(message)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        dismissed(message)
        return false
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo) async -> String? {
        dismissed(prompt)
        return nil
    }
}

/// An invisible window for web views no pane shows. WebKit stops animations and slows timers to a
/// crawl in a page that isn't in a visible window, and a transparent one counts as visible.
private final class Backstage: NSWindow {
    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        alphaValue = 0
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        canHide = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        setAccessibilityElement(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func hold(_ view: WKWebView) {
        guard let contentView else { return }
        view.removeFromSuperview()
        view.frame = contentView.bounds
        view.autoresizingMask = [.width, .height]
        contentView.addSubview(view)
        orderBack(nil)
    }
}
