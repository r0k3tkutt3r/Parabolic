import Foundation
import ParabolicKit

/// Which pages the agent may use. The answer is its session's, which asks the user when it has to.
struct SiteGate {
    var allows: (URL) -> Bool = { _ in true }
    /// Returns once the page is allowed, and throws if it won't be.
    var ask: (BrowserAction, URL) async throws(BridgeError) -> Void = { _, _ in }
}

extension SiteGate {
    init(_ session: AgentSession) {
        allows = { [weak session] in session?.allowsBrowsing($0) ?? false }
        ask = { [weak session] action, url async throws(BridgeError) in
            guard let session else { throw BridgeError("This agent is no longer in Parabolic.") }
            try await session.askToBrowse(action, on: url)
        }
    }
}
