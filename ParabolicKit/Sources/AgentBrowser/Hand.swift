import Foundation

/// Keeps track of whose doing a page is, the user's or the agent's. Both use one web view, and WebKit
/// tells neither who caused a dialog, a download or a new page. What isn't surely the user's is the agent's.
struct Hand {
    /// The last to do anything to the page.
    private(set) var isUsersLast = false
    /// The agent ran a script on this page, which may have left something behind for the user to set off.
    private(set) var isScripted = false
    private var acting = 0
    /// It has run one on some page, and going back can bring that page back as it was.
    private var hasScripted = false
    private var returns = false
    private var lastInput: ContinuousClock.Instant?
    private var navigation: (address: URL?, began: ContinuousClock.Instant)?

    var isAgentActing: Bool { acting > 0 }

    mutating func agentBegins() {
        acting += 1
        isUsersLast = false
        lastInput = nil
        navigation = nil
    }

    /// What the page does next is still the agent's, until the user does something.
    mutating func agentEnds() {
        acting -= 1
        if navigation == nil { isUsersLast = false }
    }

    mutating func scripted() {
        isScripted = true
        hasScripted = true
    }

    /// A real click or key in the page.
    mutating func touched() {
        isUsersLast = true
        lastInput = .now
    }

    /// The pane's address bar or buttons. nil when the address isn't known yet.
    mutating func userNavigates(to address: URL?) {
        isUsersLast = true
        navigation = (address, .now)
    }

    /// Enough for a dialog, a download or a file.
    var isUsersPage: Bool { isUsersLast && !isScripted && acting == 0 }

    /// Enough for a page to open unasked. On a page the agent ran a script on, only right after a click or key.
    func isUsersNavigation(isLoading: Bool) -> Bool {
        // One that led nowhere, such as back within a page, mustn't cover what a script does later.
        if let navigation, isLoading || .now - navigation.began < .seconds(1) { return true }
        return isUsersPage || isUsersLast && lastInput.map { .now - $0 < .seconds(1) } == true
    }

    func isUsersAddress(_ url: URL?) -> Bool { url != nil && navigation?.address == url }

    mutating func leaving(isUsers: Bool, isBackForward: Bool) {
        if !isUsers { isUsersLast = false }
        returns = isBackForward
    }

    mutating func arrived() {
        isScripted = returns && hasScripted
        navigation = nil
        lastInput = nil
    }

    mutating func stayed() { navigation = nil }
}
