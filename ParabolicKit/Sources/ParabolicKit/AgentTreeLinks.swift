import Foundation

/// One message, or one subagent's start or result, on its way between two dots.
public struct AgentTreePulse: Identifiable, Hashable, Sendable {
    /// How long one stays in `AgentStore.treePulses`.
    public static let lifetime: Duration = .milliseconds(1200)

    public let id: UUID
    public let from: AgentTreeNode.ID
    public let to: AgentTreeNode.ID

    public init(id: UUID = UUID(), from: AgentTreeNode.ID, to: AgentTreeNode.ID) { self.id = id; self.from = from; self.to = to }
}

extension AgentStore {
    /// How every message gets from one agent to another, so that each shows on the tree. Returns whether it went at once.
    @discardableResult
    func deliver(_ message: AgentMessage, to target: AgentSession, from sender: AgentID) -> Bool {
        setParent(sender, of: target)
        let wentAtOnce = target.deliver(message)
        pulse(from: .agent(sender), to: .agent(target.id))
        return wentAtOnce
    }

    /// Puts `child` under `parent`, unless it already has a parent or that would close a circle.
    func link(_ child: AgentID, to parent: AgentID) {
        guard let session = session(child), setParent(parent, of: session) else { return }
        session.recordChanged()
    }

    @discardableResult
    private func setParent(_ parent: AgentID, of session: AgentSession) -> Bool {
        guard session.record.parent == nil, self.session(parent) != nil else { return false }
        // A hand-edited file can already hold a circle, which the walk must come out of.
        var seen: Set<AgentID> = []
        var next: AgentID? = parent
        while let agent = next, seen.insert(agent).inserted { next = self.session(agent)?.record.parent }
        guard !seen.contains(session.id) else { return false }
        session.record.parent = parent
        return true
    }

    func keepParents(_ exists: (AgentID) -> Bool) {
        for session in sessions {
            if let parent = session.record.parent, !exists(parent) { session.record.parent = nil }
        }
    }

    struct LiveTreePulse {
        let pulse: AgentTreePulse
        /// The actual subagent whose result a folded dot is showing.
        let foldedCall: String?
    }

    public var treePulses: [AgentTreePulse] {
        liveTreePulses.compactMap { live in
            if let call = live.foldedCall {
                guard session(live.pulse.from.owner)?.transcript.subagents.contains(where: { $0.id == call }) == true else { return nil }
            }
            return live.pulse
        }
    }

    /// Shows one pulse for `AgentTreePulse.lifetime`.
    func pulse(from: AgentTreeNode.ID, to: AgentTreeNode.ID) {
        let pulse = AgentTreePulse(from: from, to: to)
        var live = LiveTreePulse(pulse: pulse, foldedCall: nil)
        if case .subagent(let owner, let call) = from, let session = session(owner),
           let child = session.transcript.subagents.first(where: { $0.id == call }), child.status != .running {
            let parent = child.parentID.map { AgentTreeNode.ID.subagent(owner: owner, call: $0) } ?? .agent(owner)
            if to == parent {
                let member = AgentTree.Member(record: session.record, subagents: session.transcript.subagents,
                                              earlier: session.transcript.earlierSubagents)
                if let routed = member.visibleReturn(pulse, from: child), routed.from != from {
                    live = LiveTreePulse(pulse: routed, foldedCall: call)
                }
            }
        }
        liveTreePulses.append(live)
        Task { [weak self] in
            try? await Task.sleep(for: AgentTreePulse.lifetime)
            self?.liveTreePulses.removeAll { $0.pulse.id == pulse.id }
        }
    }
}
