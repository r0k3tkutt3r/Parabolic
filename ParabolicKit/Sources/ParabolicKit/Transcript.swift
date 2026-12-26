import Foundation

/// One rendered row. `id` is stable for the row's lifetime so a lazy list keyed by it
/// re-lays out only the row a delta touched.
public enum TranscriptItem: Identifiable, Hashable, Sendable {
    case user(id: String, text: String, attachments: [Attachment])
    case assistant(id: String, text: String, isStreaming: Bool)
    case reasoning(id: String, text: String, isStreaming: Bool)
    case tool(ToolCard)
    case approval(ApprovalCard)
    case question(QuestionCard)
    case plan(PlanCard)
    case turnEnd(id: String, summary: TurnSummary)
    case failure(id: String, message: String)
    case handoff(id: String, Handoff)
    case notice(id: String, text: String)
    case unknown(id: String, type: String, raw: String)

    public var id: String {
        switch self {
        case .user(let id, _, _), .assistant(let id, _, _), .reasoning(let id, _, _),
             .turnEnd(let id, _), .failure(let id, _), .notice(let id, _),
             .handoff(let id, _), .unknown(let id, _, _): id
        case .tool(let card): card.call.id
        case .approval(let card): card.id
        case .question(let card): card.id
        case .plan(let card): card.id
        }
    }
}

public struct ToolCard: Hashable, Sendable {
    public var call: ToolCall { didSet { activity = call.activity } }
    /// Kept, because naming a shell command's activity decodes its input and views ask per delta.
    public private(set) var activity: ToolActivity
    public var output: String
    public var result: ToolResult?
    /// The calls a subagent this call started has made, oldest first.
    public var children: [ToolCard]
    public var isRunning: Bool { result == nil }
    public init(call: ToolCall, output: String = "", result: ToolResult? = nil, children: [ToolCard] = []) {
        self.call = call; self.activity = call.activity; self.output = output; self.result = result; self.children = children
    }

    /// The result a call still running gets when its turn ends without one.
    fileprivate mutating func settle() {
        if isRunning { result = ToolResult(output: output, isError: true) }
        for i in children.indices { children[i].settle() }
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

public struct QuestionCard: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case pending
        case answered(QuestionAnswers)
        /// Declined, or the turn ended before anyone answered.
        case expired
    }

    public var question: Question
    public var state: State
    public var id: String { "question-\(question.id.raw)" }
    public init(question: Question, state: State = .pending) { self.question = question; self.state = state }
}

public struct PlanCard: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case pending
        case decided(PlanDecision)
        /// The harness stopped waiting, or a newer plan replaced this one.
        case expired
    }

    public var plan: ProposedPlan
    public var state: State
    public var id: String { "proposed-plan-\(plan.id)" }
    public init(plan: ProposedPlan, state: State = .pending) { self.plan = plan; self.state = state }

    /// A plan whose harness is waiting holds the turn; one proposed as the turn ended doesn't.
    var holdsTurn: Bool { state == .pending && plan.reply == .request }
}

/// Folds AgentEvents into rows. Pure: the same events always give the same rows.
public struct Transcript: Sendable {
    public private(set) var items: [TranscriptItem] = []
    public private(set) var status: AgentStatus = .idle
    /// The agent's checklist as it last reported it.
    public private(set) var todos: [TodoItem] = []
    public private(set) var contextUsage: ContextUsage?
    /// Every subagent of the conversation, in the order they started.
    public private(set) var subagents: [Subagent] = []
    /// The user message that opened each task, by row id, oldest first.
    private var tasks: [String] = []
    /// The task each subagent last began working in, by the subagent's id.
    private var subagentTasks: [String: String] = [:]
    /// Row position by row id, so deltas and tool updates land on their row in O(1).
    private var positions: [String: Int] = [:]
    /// The top-level row a subagent's call is nested in, by the call's id.
    private var nested: [String: String] = [:]

    public init() {}
    public init(replaying events: some Sequence<AgentEvent>) {
        for e in events { apply(e) }
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .userMessage(let id, let text, let attachments):
            // One that steers a running turn belongs to the task already going.
            if !status.isMidTurn { tasks.append(id) }
            upsert(.user(id: id, text: text, attachments: attachments ?? []))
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
            if updateTool(call.id, { $0.call = call }) { return }
            if let parent = call.parentID, case .tool(var card)? = row(nested[parent] ?? parent),
               card.adopt(ToolCard(call: call), under: parent) {
                nested[call.id] = card.call.id
                upsert(.tool(card))
            } else {
                upsert(.tool(ToolCard(call: call)))
            }
        case .toolOutput(let id, let chunk):
            updateTool(id) { $0.output += chunk }
        case .toolFinished(let id, let result):
            updateTool(id) { $0.result = result }
        case .turnCompleted(let summary):
            settleOpenRows()
            upsert(.turnEnd(id: nextID("turn"), summary: summary))
        case .turnFailed(let message), .limitReached(let message, _):
            settleOpenRows()
            upsert(.failure(id: nextID("failure"), message: message))
        case .questionAsked(let question):
            upsert(.question(QuestionCard(question: question)))
            status = .awaitingApproval
        case .questionResolved(let id, let answers):
            guard case .question(var card)? = row("question-\(id.raw)"), card.state == .pending else { return }
            card.state = answers.map(QuestionCard.State.answered) ?? .expired
            upsert(.question(card))
            if status == .awaitingApproval && !hasPendingApproval { status = .working }
        case .planProposed(let plan):
            for (i, item) in items.enumerated() {
                if case .plan(var card) = item, card.state == .pending {
                    card.state = .expired
                    items[i] = .plan(card)
                }
            }
            upsert(.plan(PlanCard(plan: plan)))
            if plan.reply == .request { status = .awaitingApproval }
        case .planResolved(let id, let decision):
            guard case .plan(var card)? = row("proposed-plan-\(id)"), card.state == .pending else { return }
            card.state = decision.map(PlanCard.State.decided) ?? .expired
            upsert(.plan(card))
            if status == .awaitingApproval && !hasPendingApproval { status = .working }
        case .subagent(let subagent):
            if let i = subagents.firstIndex(where: { $0.id == subagent.id }) {
                // A finished one that was sent more now works for the current task.
                if subagents[i].status != .running, subagent.status == .running { subagentTasks[subagent.id] = tasks.last }
                subagents[i] = subagent
            } else {
                subagentTasks[subagent.id] = tasks.last
                subagents.append(subagent)
            }
        case .todos(let list):
            todos = list
        case .contextUsage(let usage):
            contextUsage = usage
        case .rewound(let item):
            guard let index = positions[item] else { return }
            let carded = subagents.map(\.id).filter(hasCard)
            items.removeSubrange(index...)
            positions = positions.filter { $0.value < index }
            nested = nested.filter { positions[$0.value] != nil }
            tasks.removeAll { positions[$0] == nil }
            subagentTasks = subagentTasks.compactMapValues { positions[$0] == nil ? tasks.last : $0 }
            var gone = Set(carded.filter { !hasCard($0) })
            // Parents start first, so this also takes those under a removed one that have no card of their own.
            subagents = subagents.filter { subagent in
                guard gone.contains(subagent.id) || subagent.parentID.map(gone.contains) == true else { return true }
                gone.insert(subagent.id)
                return false
            }
        case .notice(let text):
            upsert(.notice(id: nextID("notice"), text: text))
        case .handedOff(let handoff):
            contextUsage = nil
            upsert(.handoff(id: nextID("handoff"), handoff))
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
        case .sessionStarted, .fileChange, .fastMode, .permissionMode, .rateLimits, .left:
            break
        }
    }

    /// The ids of the subagents that haven't worked for the current task.
    public var earlierSubagents: Set<String> {
        Set(subagents.lazy.map(\.id).filter { subagentTasks[$0] != tasks.last })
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

    /// Something the turn can't go on without until the user answers.
    public var hasPendingApproval: Bool { !pendingRequests.isEmpty }

    /// Applies a change to a tool card, top-level or nested; false when no card has the id.
    @discardableResult
    private mutating func updateTool(_ id: String, _ change: (inout ToolCard) -> Void) -> Bool {
        guard let root = nested[id] else {
            guard case .tool(var card)? = row(id) else { return false }
            change(&card)
            upsert(.tool(card))
            return true
        }
        guard case .tool(var card)? = row(root), card.update(id, change) else { return false }
        upsert(.tool(card))
        return true
    }

    func approval(_ id: ApprovalID) -> Approval? {
        if case .approval(let card)? = row("approval-\(id.raw)") { card.approval } else { nil }
    }

    func isPending(_ id: ApprovalID) -> Bool {
        if case .approval(let card)? = row("approval-\(id.raw)") { card.state == .pending } else { false }
    }

    private func hasCard(_ call: String) -> Bool { positions[call] != nil || nested[call] != nil }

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
            case .tool(var card):
                card.settle()
                items[i] = .tool(card)
            case .approval(var card) where card.state == .pending:
                card.state = .expired
                items[i] = .approval(card)
            case .question(var card) where card.state == .pending:
                card.state = .expired
                items[i] = .question(card)
            case .plan(var card) where card.holdsTurn:
                card.state = .expired
                items[i] = .plan(card)
            default: break
            }
        }
    }
}

extension ToolCard {
    /// Nests the card under this one or the descendant with the id; false when neither has it.
    fileprivate mutating func adopt(_ child: ToolCard, under parent: String) -> Bool {
        if call.id == parent {
            children.append(child)
            return true
        }
        for i in children.indices where children[i].adopt(child, under: parent) { return true }
        return false
    }

    /// Applies a change to this card's descendant with the id; false when it has none.
    fileprivate mutating func update(_ id: String, _ change: (inout ToolCard) -> Void) -> Bool {
        for i in children.indices {
            if children[i].call.id == id {
                change(&children[i])
                return true
            }
            if children[i].update(id, change) { return true }
        }
        return false
    }
}
