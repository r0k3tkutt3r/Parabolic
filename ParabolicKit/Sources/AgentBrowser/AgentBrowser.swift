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
    /// minute, unless it asks the user something.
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
    /// The user wanted a dialog, download or file picker that this page can't have, because the agent
    /// ran a script on it.
    public private(set) var isHoldingBack = false

    @ObservationIgnored private let agent: AgentID
    @ObservationIgnored private let store: WKWebsiteDataStore
    @ObservationIgnored private let patience: Patience
    @ObservationIgnored private let gate: SiteGate
    @ObservationIgnored private let dialogs: PageDialogs
    @ObservationIgnored private let addressChanged: (URL) -> Void
    /// Holds the web view while no pane does.
    @ObservationIgnored private let backstage = Backstage(size: hiddenSize)
    @ObservationIgnored private var navigation: WKNavigation?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    /// The view still shows the page before the one that is loading.
    @ObservationIgnored private var isAwaitingPage = false
    /// Set when a script blocks the page, which may never answer again.
    @ObservationIgnored private var isHung = false
    @ObservationIgnored private var hand = Hand()
    /// Questions the user hasn't answered, either of which stops the clock on a page.
    @ObservationIgnored private var permissionsPending = 0
    @ObservationIgnored private var permissionsAsked = 0
    @ObservationIgnored private var dialogsShown = 0
    @ObservationIgnored private var downloads: [WKDownload: URL] = [:]
    /// Every frame the page has had, the ones that are gone included.
    @ObservationIgnored private var frames: [WKFrameInfo] = []
    /// Which frame each run of numbers in the last snapshot belongs to.
    @ObservationIgnored private var numbered: [(refs: ClosedRange<Int>, frame: WKFrameInfo, address: URL)] = []
    /// What the page tried since the last action and couldn't have, for the agent to know.
    @ObservationIgnored private var refusals: [String] = []
    /// The last load ended in one of them.
    @ObservationIgnored private var wasRefused = false
    private static let world = WKContentWorld.world(name: "Parabolic")

    /// `restoring` is the page it was on when Parabolic last quit.
    convenience init(agent: AgentID, restoring address: URL?, gate: SiteGate = SiteGate(), addressChanged: @escaping (URL) -> Void) {
        self.init(agent: agent, store: WKWebsiteDataStore(forIdentifier: agent.raw), restoring: address,
                  gate: gate, addressChanged: addressChanged)
    }

    init(agent: AgentID, store: WKWebsiteDataStore, restoring address: URL? = nil, patience: Patience = Patience(),
         gate: SiteGate = SiteGate(), dialogs: PageDialogs = PageDialogs(), addressChanged: @escaping (URL) -> Void = { _ in }) {
        self.agent = agent
        self.store = store
        self.patience = patience
        self.gate = gate
        self.dialogs = dialogs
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
        // Frames can't be listed, so each says that it's there. Going back shows one that already ran it.
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
                const here = () => webkit.messageHandlers.frame.postMessage(null);
                here();
                addEventListener('pageshow', event => { if (event.persisted) here(); });
                """,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        return PageView(frame: NSRect(origin: .zero, size: hiddenSize), configuration: configuration)
    }

    private func adopt(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        (view as? PageView)?.onInput = { [weak self] in self?.hand.touched() }
        view.configuration.userContentController.add(FrameListener { [weak self] in self?.frames.append($0) },
                                                     contentWorld: Self.world, name: "frame")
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

    public func open(_ url: URL) {
        hand.userNavigates(to: url)
        go(to: url)
    }

    /// Past the cache: an agent opens a page again to see what it just changed.
    private func go(to url: URL) {
        if isHung { replaceWebView() }
        load = .loading
        isAwaitingPage = true
        wasRefused = false
        moved(to: url)
        navigation = webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60))
    }

    public func reload() {
        guard load == .idle, !isHung, webView.url != nil else {
            if let address { open(address) }
            return
        }
        hand.userNavigates(to: webView.url)
        webView.reloadFromOrigin()
    }

    /// After a page that didn't open, back is the one before it, which is still there.
    public func goBack() {
        guard isFailed, webView.url != nil else {
            hand.userNavigates(to: nil)
            webView.goBack()
            return
        }
        load = .idle
        pageChanged()
    }
    public func goForward() {
        hand.userNavigates(to: nil)
        webView.goForward()
    }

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
        frames = []
        numbered = []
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
        defer { refusals = [] }
        let result = try await answer(action)
        // The user can have moved it on meanwhile, and what they see isn't the agent's to know.
        guard shown.allSatisfy(gate.allows) else { throw BridgeError("The user opened another site in your browser meanwhile.") }
        return result
    }

    private func answer(_ action: BrowserAction) async throws(BridgeError) -> String {
        guard dialogsShown == 0 else { throw BridgeError(Self.userIsAsked) }
        if case .navigate(let url) = action {
            try await gate.ask(action, url)
            hand.agentBegins()
            defer { hand.agentEnds() }
            go(to: url)
            await settle(for: patience.page)
            if wasRefused, let refusal = refusals.last { throw BridgeError(refusal) }
            return try outcome("Opened")
        }
        guard address != nil else { throw BridgeError("No page is open in your browser. Open one with browser_navigate.") }
        try await permit(action)
        await settle(for: patience.settling)
        // It may have moved on by itself while it loaded.
        try await permit(action)
        if case .failed(let reason) = load { throw BridgeError(failure(reason)) }
        guard !isAwaitingPage else { throw BridgeError("\(address?.absoluteString ?? "The page") hasn't answered yet. Try again in a moment.") }
        guard !isHung else { throw BridgeError("The page stopped responding. Open it again with browser_navigate.") }
        switch action {
        case .navigate: return ""
        case .read:
            let text = try await library("return parabolic.read()")
            return clipped("\(page)\n\n\(text)" + (await sections(.read)))
        case .snapshot:
            numbered = []
            let main = try await library("return parabolic.snapshot(0)")
            let elements = FrameContent(main)
            let rest = await sections(.snapshot, after: elements?.count ?? 0)
            let text = elements?.text ?? ""
            return "\(page)\n\n\(text.isEmpty && rest.isEmpty ? "Nothing on this page can be clicked or typed into." : text)\(rest)"
        case .click(let ref):
            let frame = try frame(of: ref)
            return try await act { () async throws(BridgeError) in
                try await library("return parabolic.click(ref)", ["ref": ref], in: frame)
            }
        case .type(let ref, let text):
            let frame = try frame(of: ref)
            return try await act { () async throws(BridgeError) in
                try await library("return parabolic.type(ref, text)", ["ref": ref, "text": text], in: frame)
            }
        case .eval(let js):
            hand.scripted()
            return clipped(try await act { () async throws(BridgeError) in
                // Again, in case another page came up just before it ran.
                defer { hand.scripted() }
                return try await evaluate(js)
            })
        case .screenshot:
            return try await screenshot()
        }
    }

    /// Runs something that may lead to another page, and waits for that page.
    private func act(_ body: () async throws(BridgeError) -> String) async throws(BridgeError) -> String {
        hand.agentBegins()
        defer { hand.agentEnds() }
        let before = webView.url, loading = navigation
        var asked = permissionsAsked
        let result = try await body()
        try? await Task.sleep(for: patience.click)
        await settle(for: patience.settling)
        // A page the user has just allowed takes as long to start as one that needed no asking.
        while asked != permissionsAsked {
            asked = permissionsAsked
            try? await Task.sleep(for: patience.click)
            await settle(for: patience.settling)
        }
        guard webView.url != before || navigation !== loading else { return result + notes }
        return "\(result)\n\(try outcome("Now on"))"
    }

    /// The addresses an answer could tell of: the page shown, and the one asked for.
    private var shown: [URL] { (isFailed ? [address] : [address, webView.url]).compactMap(\.self) }

    private func permit(_ action: BrowserAction) async throws(BridgeError) {
        // Allowing a site once ends when the page moves on, so one that keeps moving would ask forever.
        for _ in 1...3 {
            guard let url = shown.first(where: { !gate.allows($0) }) else { return }
            try await gate.ask(action, url)
        }
        if !shown.allSatisfy(gate.allows) { throw BridgeError("The page keeps moving to other sites. Try again in a moment.") }
    }

    private static let userIsAsked = "The page is showing the user a dialog. Try again once they have answered it."

    private func frame(of ref: Int) throws(BridgeError) -> WKFrameInfo? {
        guard let part = numbered.first(where: { $0.refs.contains(ref) }) else { return nil }
        guard gate.allows(part.address) else { throw BridgeError("Element [\(ref)] is out of reach. Take a new browser_snapshot.") }
        return part.frame
    }

    private enum Reading { case read, snapshot }

    /// What the page's visible frames hold, each under its address. One from a site that isn't allowed
    /// is only named: asking about every advertisement would teach the user to say yes.
    private func sections(_ reading: Reading, after listed: Int = 0) async -> String {
        var sections = "", seen: Set<String> = [], live: [WKFrameInfo] = [], last = listed
        for frame in frames where !frame.isMainFrame {
            let call = reading == .read ? "return parabolic.frame(parabolic.read())" : "return parabolic.snapshot(first)"
            guard case .success(let answer)? = await result(of: PageScript.library + call, ["first": last], in: Self.world,
                                                            within: patience.probe, frame: frame),
                  let content = FrameContent(answer), seen.insert(content.id).inserted else { continue }
            live.append(frame)
            let site = content.site
            guard content.isVisible, site != nil || !content.text.isEmpty else { continue }
            sections += "\n\n--- Frame \(content.address) ---\n"
            guard let site, mayShow(site) else {
                sections += site == nil ? "Not shown: it doesn't say which site it's from."
                    : "Not shown: it's from another site. To ask the user for it, open it with browser_navigate."
                continue
            }
            sections += content.text
            if content.count > 0 { numbered.append((last + 1 ... last + content.count, frame, site)) }
            last += content.count
        }
        frames = live
        return sections
    }

    private func mayShow(_ site: URL?) -> Bool { site.map(gate.allows) ?? false }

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

    /// Notes it for the agent, unless it tells of a page that only the user has been to.
    private func refuse(_ what: String) {
        if shown.allSatisfy(gate.allows) { note(what) }
    }

    private func note(_ refusal: String) {
        // A page can go on trying for hours before the agent is back.
        refusals = refusals.suffix(4) + [refusal]
    }

    private func dismissed(_ dialog: String) {
        refuse("The page showed a dialog, which was dismissed: \"\(dialog)\"")
    }

    private func clipped(_ text: String) -> String {
        text.count <= Self.maxText ? text
            : "\(text.prefix(Self.maxText))\n\n[\(text.count - Self.maxText) more characters. browser_eval can read a part of the page.]"
    }

    /// Waits for the page to finish loading.
    private func settle(for patience: Duration) async {
        var deadline = ContinuousClock.now + patience
        while load == .loading || permissionsPending > 0, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
            // The user has as long as they like.
            if permissionsPending > 0 { deadline = .now + patience }
        }
        // The view can hear of a new title only after it says the page finished.
        if load == .idle, !isHung, dialogsShown == 0, let current = try? await run("return document.title", in: Self.world) { title = current }
    }

    private func library(_ call: String, _ arguments: [String: Any] = [:],
                         in frame: WKFrameInfo? = nil) async throws(BridgeError) -> String {
        try await run(PageScript.library + call, arguments, in: Self.world, frame: frame)
    }

    private func evaluate(_ js: String) async throws(BridgeError) -> String {
        var js = js.trimmingCharacters(in: .whitespacesAndNewlines)
        while js.hasSuffix(";") { js = String(js.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        // Making the function parses the script without running it.
        let parses = try? await run("return 'yes'; (async () => (\(js)\n))", in: .page)
        return try await run(PageScript.evaluation(of: js, isExpression: parses == "yes"), in: .page)
    }

    /// Runs a function body in the page. One that never finishes must not keep the agent waiting forever.
    private func run(_ body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld,
                     frame: WKFrameInfo? = nil) async throws(BridgeError) -> String {
        if let result = await result(of: body, arguments, in: world, within: patience.script, frame: frame) { return try result.get() }
        guard dialogsShown == 0 else { throw BridgeError(Self.userIsAsked) }
        let limit = "The script didn't finish within \(patience.script.components.seconds) seconds."
        // It may only be waiting for something; the page is lost only if nothing else runs either.
        if await result(of: "return ''", in: Self.world, within: patience.probe) != nil { throw BridgeError(limit) }
        isHung = true
        throw BridgeError(limit + " The page stopped responding. Open it again with browser_navigate.")
    }

    /// nil when time runs out.
    private func result(of body: String, _ arguments: [String: Any] = [:], in world: WKContentWorld,
                        within limit: Duration, frame: WKFrameInfo? = nil) async -> Result<String, BridgeError>? {
        let view = webView
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Result<String, BridgeError>?, Never>? = continuation
            var timeout: Task<Void, Never>?
            func finish(_ result: Result<String, BridgeError>?) {
                waiting?.resume(returning: result)
                waiting = nil
                timeout?.cancel()
            }
            view.callAsyncJavaScript(body, arguments: arguments, in: frame, in: world) { outcome in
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

    /// Empties the frames a picture mustn't show, those from sites that aren't allowed.
    private func blankFrames() async throws(BridgeError) -> [WKFrameInfo] {
        var blank: [WKFrameInfo] = []
        for frame in frames where !frame.isMainFrame {
            guard let answer = await result(of: PageScript.library + "return parabolic.frame('')", in: Self.world,
                                            within: patience.probe, frame: frame) else {
                await show(blank)
                throw BridgeError("A frame on the page isn't answering, so there's no telling what the picture would show. Try again in a moment.")
            }
            guard case .success(let text) = answer, let content = FrameContent(text), !mayShow(content.site) else { continue }
            _ = await result(of: "document.documentElement.style.setProperty('display', 'none', 'important'); return ''",
                             in: Self.world, within: patience.probe, frame: frame)
            blank.append(frame)
        }
        return blank
    }

    private func show(_ blank: [WKFrameInfo]) async {
        for frame in blank {
            _ = await result(of: "document.documentElement.style.removeProperty('display'); return ''",
                             in: Self.world, within: patience.probe, frame: frame)
        }
    }

    private func screenshot() async throws(BridgeError) -> String {
        let blank = try await blankFrames()
        do {
            let image: NSImage
            do {
                image = try await webView.takeSnapshot(configuration: nil)
            } catch {
                await show(blank)
                throw error
            }
            await show(blank)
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
        wasRefused = false
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isAwaitingPage = false
        frames = []
        numbered = []
        isHoldingBack = false
        hand.arrived()
        pageChanged()
    }

    /// Only pages: WebKit hands other links to the app they belong to, which nobody asked for.
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased(),
              ["http", "https", "about", "blob", "data", "javascript"].contains(scheme) else {
            refuse("This browser doesn't open \(action.request.url?.scheme?.lowercased() ?? ""): links.")
            return .cancel
        }
        let isPage = action.targetFrame?.isMainFrame ?? true, isUsers = hand.isUsersNavigation(isLoading: load == .loading)
        // A page's own frames come with it, but a script or a link can use one to reach a site.
        let isAgents = isPage || hand.isScripted || [.linkActivated, .formSubmitted].contains(action.navigationType)
        if !isUsers, isAgents, !gate.allows(url), await !mayGo(to: url) { return .cancel }
        if isPage { hand.leaving(isUsers: isUsers, isBackForward: action.navigationType == .backForward) }
        return action.shouldPerformDownload && isUsersPage ? .download : .allow
    }

    /// For a page that a click, a script or a redirect of the agent's leads to.
    private func mayGo(to url: URL) async -> Bool {
        guard hand.isAgentActing else {
            // No call is waiting that could ask.
            note("The page tried to open \(url.absoluteString), which needs the user's permission. "
                 + "To ask for it, open it with browser_navigate.")
            return false
        }
        permissionsPending += 1
        permissionsAsked += 1
        defer { permissionsPending -= 1 }
        do {
            try await gate.ask(.navigate(url), url)
            return true
        } catch {
            note(error.description)
            return false
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        let isAttachment = disposition?.lowercased().hasPrefix("attachment") == true
        if response.canShowMIMEType, !isAttachment || !isUsersPage { return .allow }
        // The address they typed is theirs even while the page before it is the agent's.
        if isUsersPage || hand.isUsersAddress(response.response.url) { return .download }
        holdBack()
        refuse("\(response.response.url?.absoluteString ?? "That") is a file to download, which this browser can't do.")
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

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    private func failed(_ navigation: WKNavigation?, _ error: any Error) {
        // One that a newer page replaced has nothing left to say.
        guard navigation === self.navigation else { return }
        isAwaitingPage = false
        hand.stayed()
        let error = error as NSError
        let isCancelled = error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled
        let isRefused = error.domain == "WebKitErrorDomain" && error.code == 102
        wasRefused = isRefused
        if isCancelled || isRefused, webView.url != nil {
            // The page before it is still there.
            load = .idle
        } else {
            if let asked = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL { moved(to: asked) }
            load = .failed(isRefused ? refusals.last ?? "it's a file, not a page." : error.localizedDescription)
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
        if await ask(.alert, message, from: frame) == nil { dismissed(message) }
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let answer = await ask(.confirm, message, from: frame) else {
            dismissed(message)
            return false
        }
        return answer.isYes
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let answer = await ask(.prompt(suggested: defaultText ?? ""), prompt, from: frame) else {
            dismissed(prompt)
            return nil
        }
        return answer.text
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard isUsersPage, let window = webView.window else {
            holdBack()
            refuse("The page asked for a file, which this browser can't give it.")
            return nil
        }
        dialogsShown += 1
        defer { dialogsShown -= 1 }
        return await dialogs.pickFiles(parameters.allowsMultipleSelection, parameters.allowsDirectories, window)
    }

    private struct Answer {
        let text: String?
        var isYes: Bool { text != nil }
    }

    /// Puts the page's question to the user, if it's theirs to answer; nil if it's the agent's.
    private func ask(_ kind: PageQuestion.Kind, _ text: String, from frame: WKFrameInfo) async -> Answer? {
        guard isUsersPage, let window = webView.window else {
            holdBack()
            return nil
        }
        dialogsShown += 1
        defer { dialogsShown -= 1 }
        return Answer(text: await dialogs.ask(PageQuestion(kind: kind, host: frame.securityOrigin.host, text: text), window))
    }

    /// Whether what the page does now is surely the user's doing, in the pane in front of them.
    private var isUsersPage: Bool { hand.isUsersPage && webView.window != nil && webView.window !== backstage }

    private func holdBack() {
        if hand.isScripted, hand.isUsersLast, webView.window !== backstage { isHoldingBack = true }
    }
}

extension AgentBrowser: WKDownloadDelegate {
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                         suggestedFilename: String) async -> URL? {
        let file = DownloadName.free(DownloadName.safe(suggestedFilename), in: dialogs.downloads, taken: Set(downloads.values))
        downloads[download] = file
        return file
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard var file = downloads.removeValue(forKey: download) else { return }
        // So that opening it warns, as it does for any browser's downloads.
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
                                       kLSQuarantineAgentNameKey as String: "Parabolic"]
        try? file.setResourceValues(values)
        // Bounces the Downloads folder in the Dock.
        DistributedNotificationCenter.default().postNotificationName(.init("com.apple.DownloadFileFinished"), object: file.path)
    }

    public func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let name = downloads.removeValue(forKey: download)?.lastPathComponent ?? "The file"
        guard let window = webView.window, window !== backstage else { return }
        let question = PageQuestion(kind: .alert, host: download.originalRequest?.url?.host() ?? "",
                                    text: "\(name) didn’t download: \(error.localizedDescription)")
        Task { _ = await dialogs.ask(question, window) }
    }
}

/// A web view that tells of real clicks and keys. Scripts make events too, but never through here.
private final class PageView: WKWebView {
    var onInput: () -> Void = {}

    override func mouseDown(with event: NSEvent) {
        onInput()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onInput()
        super.keyDown(with: event)
    }
}

/// The web view keeps what listens to it, so this stands in for the browser that keeps the web view.
private final class FrameListener: NSObject, WKScriptMessageHandler {
    private let heard: (WKFrameInfo) -> Void
    init(_ heard: @escaping (WKFrameInfo) -> Void) { self.heard = heard }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        heard(message.frameInfo)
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
