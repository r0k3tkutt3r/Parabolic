/// Stands in for a harness that isn't built yet: every send fails the turn with `reason`.
final class UnavailableHarness: Harness {
    let kind: HarnessKind
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let reason: String

    init(kind: HarnessKind, reason: String) {
        self.kind = kind
        self.reason = reason
        (events, continuation) = AsyncStream.makeStream()
    }

    func start(_ config: AgentConfig) async throws -> SessionRef? { nil }

    func send(_ input: UserInput) async throws {
        continuation.yield(.turnFailed(reason))
        continuation.yield(.status(.idle))
    }

    func interrupt() async throws {}
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {}
    func perform(_ action: HarnessAction) async throws {}
    func stop() async { continuation.finish() }
}
