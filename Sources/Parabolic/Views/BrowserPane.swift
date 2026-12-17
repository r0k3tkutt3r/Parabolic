import SwiftUI
import WebKit
import ParabolicKit

/// Each agent's web page, kept while its pane is hidden so showing it again picks up where it was.
/// Every agent has cookies and logins of its own.
@MainActor @Observable
final class BrowserLibrary {
    @ObservationIgnored private var pages: [AgentID: WebPage] = [:]

    func page(of agent: AgentID) -> WebPage {
        if let page = pages[agent] { return page }
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: agent.raw)
        let page = WebPage(configuration: configuration)
        pages[agent] = page
        return page
    }

    /// Past the cache: an agent opens a page again to see what it just changed.
    func load(_ url: URL, for agent: AgentID) {
        page(of: agent).load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    /// Ends a removed agent's page and deletes its cookies and logins.
    func forget(_ agent: AgentID) {
        pages[agent] = nil
        Task {
            // WebKit refuses while the page is still winding down.
            for _ in 0..<10 {
                try? await Task.sleep(for: .seconds(1))
                if (try? await WKWebsiteDataStore.remove(forIdentifier: agent.raw)) != nil { return }
            }
        }
    }
}

/// An agent's browser, for the user to watch.
struct BrowserPane: View {
    let session: AgentSession
    @Environment(BrowserLibrary.self) private var browsers
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var theme

    var body: some View {
        let page = browsers.page(of: session.id)
        Group {
            if let asked = session.record.browserURL {
                let url = page.url ?? asked
                VStack(spacing: 0) {
                    PaneBar {
                        // Loads the address again, so a page that failed (a server still starting) gets another try.
                        Button("Reload", systemImage: "arrow.clockwise") { browsers.load(url, for: session.id) }
                            .help("Reload")
                        Text(url.absoluteString)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        if page.isLoading { ProgressView().controlSize(.small) }
                        Button("Open in Your Browser", systemImage: "arrow.up.forward.square") { openURL(url) }
                            .help("Open in your browser")
                    }
                    WebView(page)
                }
            } else {
                ContentUnavailableView("No page open", systemImage: "globe",
                                       description: Text("Pages \(session.record.name) opens show here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme[.surface])
        .onAppear {
            // After a relaunch the agent's page isn't loaded yet.
            if page.url == nil, !page.isLoading, let url = session.record.browserURL { browsers.load(url, for: session.id) }
        }
    }
}
