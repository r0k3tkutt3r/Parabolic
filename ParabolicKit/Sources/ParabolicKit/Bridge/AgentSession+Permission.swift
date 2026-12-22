import Foundation

/// The tool calls that wait for a card Parabolic raised itself, and what the user's answers allow.
/// The CLIs ask about tools by name; these questions depend on what a call would do.
@MainActor final class BridgePermissions {
    fileprivate var waiting: [ApprovalID: CheckedContinuation<ApprovalDecision?, Never>] = [:]
    fileprivate var sites: Set<WebSite> = []
    /// Allowed once, so only until the browser goes elsewhere.
    fileprivate var visiting: Set<WebSite> = []
    fileprivate var recipients: Set<Recipient> = []

    /// An agent and the mode it was in, since a looser one is a new question.
    fileprivate struct Recipient: Hashable {
        let agent: AgentID
        let mode: PermissionMode
    }

    /// Lets the call go on; false when none waits for this card.
    func answer(_ id: ApprovalID, _ decision: ApprovalDecision?) -> Bool {
        guard let call = waiting.removeValue(forKey: id) else { return false }
        call.resume(returning: decision)
        return true
    }

    /// Ends the wait of every call whose card the turn's end, or a cleared conversation, took away.
    func follow(_ transcript: Transcript) {
        for id in waiting.keys where !transcript.isPending(id) { _ = answer(id, nil) }
    }

    func moved(to site: WebSite?) { visiting.formIntersection([site].compactMap(\.self)) }

    func forget() {
        sites = []
        visiting = []
        recipients = []
    }
}

extension AgentSession {
    /// Whether the agent's browser may be on this page without asking.
    public func allowsBrowsing(_ url: URL) -> Bool {
        guard permissionMode != .auto, let site = WebSite(url), !site.isOnThisMac else { return true }
        return permissions.sites.contains(site) || permissions.visiting.contains(site)
    }

    /// Asks the user about a page on a site not allowed yet, and throws if the answer isn't yes.
    public func askToBrowse(_ action: BrowserAction, on url: URL) async throws(BridgeError) {
        guard !allowsBrowsing(url), let site = WebSite(url) else { return }
        let (summary, detail) = action.request(on: url, site)
        let approval = Approval(
            id: ApprovalID("bridge-\(UUID().uuidString)"), tool: "Browser", summary: summary, detail: detail,
            note: "\(site) isn’t on this Mac. Allowing once lasts until this agent’s browser goes to another site.",
            grant: Grant([.site(site.description)], lasts: .conversation))
        switch await ask(approval) {
        case .allowForSession: permissions.sites.insert(site)
        case .allowOnce: permissions.visiting.insert(site)
        case .deny: throw BridgeError("The user didn't allow your browser to use \(site).")
        case nil: throw BridgeError("Using \(site) in your browser needs the user's permission, and they didn't answer.")
        }
    }

    /// Asks the user before a message goes to an agent that may do more unasked than this one.
    func askToMessage(_ target: AgentSession, _ text: String) async throws(BridgeError) {
        var allowed = permissionMode
        while target.permissionMode.isLooser(than: allowed) {
            let mode = target.permissionMode, name = target.record.name
            let recipient = BridgePermissions.Recipient(agent: target.id, mode: mode)
            if permissions.recipients.contains(recipient) { return }
            let label = target.record.harness.label(for: mode)
            let approval = Approval(
                id: ApprovalID("bridge-\(UUID().uuidString)"), tool: "Send message", summary: "To \(name), in “\(label)”", detail: text,
                note: "\(name) asks you about less than this agent, which is in “\(record.harness.label(for: permissionMode))”.",
                grant: Grant([.messages(to: name, mode: label)], lasts: .conversation))
            switch await ask(approval) {
            case .allowForSession: permissions.recipients.insert(recipient)
            case .allowOnce: allowed = mode
            case .deny: throw BridgeError("The user didn't allow this message to \(name).")
            case nil: throw BridgeError("Messaging \(name) needs the user's permission, and they didn't answer.")
            }
        }
    }

    /// Shows a card and waits for the answer; nil when it went unanswered.
    private func ask(_ approval: Approval) async -> ApprovalDecision? {
        // Between turns nothing would ever take the card down.
        guard status == .working || status == .awaitingApproval, !Task.isCancelled else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { call in
                permissions.waiting[approval.id] = call
                ingest(.approvalRequested(approval))
            }
        } onCancel: {
            Task { @MainActor in withdraw(approval.id) }
        }
    }

    private func withdraw(_ id: ApprovalID) {
        if permissions.answer(id, nil) { ingest(.approvalResolved(id: id, decision: nil)) }
    }

    /// Takes down every card a call waits for, when the agent is stopped or goes away.
    func withdrawRequests() { permissions.waiting.keys.forEach(withdraw) }
}

extension PermissionMode {
    /// Whether it lets an agent do more without asking the user.
    func isLooser(than other: PermissionMode) -> Bool { latitude > other.latitude }

    private var latitude: Int {
        switch self {
        case .plan: 0
        case .default: 1
        case .acceptEdits: 2
        case .auto: 3
        }
    }
}

extension BrowserAction {
    /// What a card says the agent wants to do on a page, and the rest of it.
    fileprivate func request(on url: URL, _ site: WebSite) -> (summary: String, detail: String?) {
        let address = url.absoluteString
        return switch self {
        case .navigate: ("Open \(address)", nil)
        case .read: ("Read the page on \(site)", address)
        case .snapshot: ("List what can be used on \(site)", address)
        case .screenshot: ("Take a picture of \(site)", address)
        case .click(let ref): ("Click [\(ref)] on \(site)", address)
        case .type(let ref, let text): ("Type into [\(ref)] on \(site)", "\(address)\n\n\(text)")
        case .eval(let js): ("Run a script on \(site)", "\(address)\n\n\(js)")
        }
    }
}
