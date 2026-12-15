import Foundation

/// One rendered row. `id` is stable for the row's lifetime so a lazy list keyed by it
/// re-lays out only the row a delta touched.
public enum TranscriptItem: Identifiable, Hashable, Sendable {
    case user(id: String, text: String)
    case assistant(id: String, text: String, isStreaming: Bool)
    case reasoning(id: String, text: String, isStreaming: Bool)
    case tool(ToolCard)
    case approval(ApprovalCard)
    case turnEnd(id: String, summary: TurnSummary)
    case failure(id: String, message: String)
    case notice(id: String, text: String)
    case unknown(id: String, type: String, raw: String)

    public var id: String {
        switch self {
        case .user(let id, _), .assistant(let id, _, _), .reasoning(let id, _, _),
             .turnEnd(let id, _), .failure(let id, _), .notice(let id, _),
             .unknown(let id, _, _): id
        case .tool(let card): card.call.id
        case .approval(let card): card.id
        }
    }
}

public struct ToolCard: Hashable, Sendable {
    public var call: ToolCall { didSet { activity = call.activity } }
    /// Kept, because naming a shell command's activity decodes its input and views ask per delta.
    public private(set) var activity: ToolActivity
    public var output: String
    public var result: ToolResult?
    public var isRunning: Bool { result == nil }
    public init(call: ToolCall, output: String = "", result: ToolResult? = nil) {
        self.call = call; self.activity = call.activity; self.output = output; self.result = result
    }
}

public struct ApprovalCard: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case pending
        case decided(ApprovalDecision)
        /// The turn ended before anyone answered.
        case expired
    }

    public var approval: Approval
    public var state: State
    public var id: String { "approval-\(approval.id.raw)" }
    public init(approval: Approval, state: State = .pending) { self.approval = approval; self.state = state }
}

/// Folds AgentEvents into rows. Pure: the same events always give the same rows.
public struct Transcript: Sendable {
    public private(set) var items: [TranscriptItem] = []
    public private(set) var status: AgentStatus = .idle
    /// Row position by row id, so deltas and tool updates land on their row in O(1).
    private var positions: [String: Int] = [:]

    public init() {}
    public init(replaying events: some Sequence<AgentEvent>) {
        for e in events { apply(e) }
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .userMessage(let id, let text):
            upsert(.user(id: id, text: text))
        case .assistantDelta(let id, let text):
            if case .assistant(_, let sofar, _)? = row(id) {
                upsert(.assistant(id: id, text: sofar + text, isStreaming: true))
            } else {
                upsert(.assistant(id: id, text: text, isStreaming: true))
            }
        case .assistantMessage(let id, let text):
            upsert(.assistant(id: id, text: text, isStreaming: false))
        case .reasoningDelta(let id, let text):
            if case .reasoning(_, let sofar, _)? = row(id) {
                upsert(.reasoning(id: id, text: sofar + text, isStreaming: true))
            } else {
                upsert(.reasoning(id: id, text: text, isStreaming: true))
            }
        case .reasoningMessage(let id, let text):
            upsert(.reasoning(id: id, text: text, isStreaming: false))
        case .toolStarted(let call):
            if case .tool(var card)? = row(call.id) {
                card.call = call
                upsert(.tool(card))
            } else {
                upsert(.tool(ToolCard(call: call)))
            }
        case .toolOutput(let id, let chunk):
            guard case .tool(var card)? = row(id) else { return }
            card.output += chunk
            upsert(.tool(card))
        case .toolFinished(let id, let result):
            guard case .tool(var card)? = row(id) else { return }
            card.result = result
            upsert(.tool(card))
        case .turnCompleted(let summary):
            settleOpenRows()
            upsert(.turnEnd(id: nextID("turn"), summary: summary))
        case .turnFailed(let message):
            settleOpenRows()
            upsert(.failure(id: nextID("failure"), message: message))
        case .notice(let text):
            upsert(.notice(id: nextID("notice"), text: text))
        case .cleared:
            self = Transcript()
        case .unknown(let type, let raw):
            upsert(.unknown(id: nextID("unknown"), type: type, raw: raw))
        case .status(let status):
            // A steering message or tool progress mid-turn mustn't hide a question still waiting on the user.
            self.status = status == .working && hasPendingApproval ? .awaitingApproval : status
        case .approvalRequested(let approval):
            upsert(.approval(ApprovalCard(approval: approval)))
            status = .awaitingApproval
        case .approvalResolved(let id, let decision):
            let row = "approval-\(id.raw)"
            guard case .approval(var card)? = self.row(row), card.state == .pending else { return }
            card.state = decision.map(ApprovalCard.State.decided) ?? .expired
            upsert(.approval(card))
            if status == .awaitingApproval && !hasPendingApproval { status = .working }
        case .sessionStarted, .fileChange, .fastMode, .permissionMode:
            break
        }
    }

    /// Final messages for the rows still streaming. Deltas aren't persisted, so a turn that ends
    /// without its final messages (an interrupt, a failure) keeps its partial text only through these.
    public var unfinishedMessages: [AgentEvent] {
        items.compactMap { item in
            switch item {
            case .assistant(let id, let text, true): .assistantMessage(id: id, text: text)
            case .reasoning(let id, let text, true): .reasoningMessage(id: id, text: text)
            default: nil
            }
        }
    }

    private var hasPendingApproval: Bool {
        items.contains { if case .approval(let card) = $0 { card.state == .pending } else { false } }
    }

    private func row(_ id: String) -> TranscriptItem? {
        positions[id].map { items[$0] }
    }

    private mutating func upsert(_ item: TranscriptItem) {
        if let i = positions[item.id] {
            items[i] = item
        } else {
            positions[item.id] = items.count
            items.append(item)
        }
    }

    /// Row ids for rows the harness gives no id; position keeps them unique and replay-stable.
    private func nextID(_ kind: String) -> String { "\(kind)-\(items.count)" }

    /// A turn that ends (interrupted, failed) leaves nothing streaming or running.
    private mutating func settleOpenRows() {
        for (i, item) in items.enumerated() {
            switch item {
            case .assistant(let id, let text, true): items[i] = .assistant(id: id, text: text, isStreaming: false)
            case .reasoning(let id, let text, true): items[i] = .reasoning(id: id, text: text, isStreaming: false)
            case .tool(var card) where card.isRunning:
                card.result = ToolResult(output: card.output, isError: true)
                items[i] = .tool(card)
            case .approval(var card) where card.state == .pending:
                card.state = .expired
                items[i] = .approval(card)
            default: break
            }
        }
    }
}
