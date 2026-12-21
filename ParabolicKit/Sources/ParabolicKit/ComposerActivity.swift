/// The work state that can show activity at the edge of an agent's composer.
public struct ComposerActivity: Equatable, Sendable {
    private let status: AgentStatus
    private let permitsBand: Bool
    private let hasPendingRequest: Bool

    public init(status: AgentStatus, permitsBand: Bool, hasPendingRequest: Bool = false) {
        self.status = status
        self.permitsBand = permitsBand
        self.hasPendingRequest = hasPendingRequest
    }

    public var showsBand: Bool {
        status == .working && permitsBand && !hasPendingRequest
    }

    /// Returning from a request, a reset wait or a focus change is part of the same turn.
    public func startsSweep(after previous: Self) -> Bool {
        showsBand && !previous.status.isMidTurn
    }
}
