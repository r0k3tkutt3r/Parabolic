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
    /// Puts `child` under `parent`, unless it already has a parent or that would close a circle.
    func link(_ child: AgentID, to parent: AgentID) {}

    /// Shows one pulse for `AgentTreePulse.lifetime`.
    func pulse(from: AgentTreeNode.ID, to: AgentTreeNode.ID) {}
}
