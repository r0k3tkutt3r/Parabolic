import Foundation
import ParabolicKit
import WebKit

/// Every agent's browser, made when it's first used.
@Observable
public final class AgentBrowsers {
    @ObservationIgnored private var browsers: [AgentID: AgentBrowser] = [:]

    public init() {}

    /// The session remembers the page, to open it again after a relaunch.
    public func browser(of session: AgentSession) -> AgentBrowser {
        if let browser = browsers[session.id] { return browser }
        let browser = AgentBrowser(agent: session.id, restoring: session.record.browserURL, gate: SiteGate(session)) { [weak session] in
            session?.remember(page: $0)
        }
        browsers[session.id] = browser
        return browser
    }

    /// Ends a removed agent's page and deletes its cookies and logins.
    public func forget(_ agent: AgentID) {
        browsers.removeValue(forKey: agent)?.close()
        Task { await Self.removeData(of: agent) }
    }

    static func removeData(of agent: AgentID) async {
        // WebKit can crash here if this is its first call since launch.
        _ = WKWebViewConfiguration()

        // WebKit refuses while the page is still winding down.
        for _ in 0..<20 {
            if (try? await WKWebsiteDataStore.remove(forIdentifier: agent.raw)) != nil { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}
