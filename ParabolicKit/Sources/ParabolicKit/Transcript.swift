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
    /// What Parabolic told the agent on its own account.
    case told(id: String, text: String)
    case compaction(Compaction)
    case unknown(id: String, type: String, raw: String)

    public var id: String {
        switch self {
        case .user(let id, _, _), .assistant(let id, _, _), .reasoning(let id, _, _),
             .turnEnd(let id, _), .failure(let id, _), .notice(let id, _),
             .handoff(let id, _), .told(let id, _), .unknown(let id, _, _): id
        case .tool(let card): card.call.id
        case .approval(let card): card.id
        case .question(let card): card.id
        case .plan(let card): card.id
        case .compaction(let compaction): "compaction-\(compaction.id)"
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
    fileprivate mutating func settle(keeping running: Set<String>) {
        guard !running.contains(call.id) else { return }
        if isRunning { result = ToolResult(output: output, isError: true) }
        for i in children.indices { children[i].settle(keeping: running) }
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
    public var status: AgentStatus { childRequests.isEmpty ? turnStatus : .awaitingApproval }
    private(set) var turnStatus: AgentStatus = .idle
    private var childRequests: Set<String> = []
    /// The agent's checklist as it last reported it.
    public private(set) var todos: [TodoItem] = []
    public private(set) var contextUsage: ContextUsage?
    /// Every subagent of the conversation, in the order they started.
    public private(set) var subagents: [Subagent] = []
    /// The user message that opened each task, by row id, oldest first.
    private var tasks: [String] = []
    private var nextTask: String?
    private struct SubagentState: Sendable {
        let subagent: Subagent
        let reportedID: String
        let rows: Int
        let task: String?
    }
    private var subagentHistory: [String: [SubagentState]] = [:]
    /// A resumed thread can be reported under a different tool call.
    private var subagentAliases: [String: String] = [:]
    /// Row position by row id, so deltas and tool updates land on their row in O(1).
    private var positions: [String: Int] = [:]
    private struct Nesting: Sendable {
        /// The top-level row the call is in.
        let root: String
        /// How many rows there were when it came, so a rewind can tell whether to keep it.
        let rows: Int
    }
    /// Where each call of a subagent is, by the call's id.
    private var nested: [String: Nesting] = [:]

    public init() {}
    public init(replaying events: some Sequence<AgentEvent>) {
        for e in events { apply(e) }
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case .userMessage(let id, let text, let attachments):
            if !turnStatus.isMidTurn, nextTask == nil { nextTask = id }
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
            if let parent = call.parentID.map(subagentID), case .tool(var card)? = row(nested[parent]?.root ?? parent),
               card.adopt(ToolCard(call: call), under: parent) {
                nested[call.id] = Nesting(root: card.call.id, rows: items.count)
                upsert(.tool(card))
            } else {
                upsert(.tool(ToolCard(call: call)))
            }
        case .toolOutput(let id, let chunk):
            updateTool(id) { $0.output += chunk }
        case .toolFinished(let id, let result):
            updateTool(id) { $0.result = result }
        case .turnCompleted(let summary):
            beginTask()
            settleOpenRows()
            upsert(.turnEnd(id: nextID("turn"), summary: summary))
        case .turnFailed(let message), .limitReached(let message, _):
            beginTask()
            settleOpenRows()
            upsert(.failure(id: nextID("failure"), message: message))
        case .questionAsked(let question):
            openRequest(.question(QuestionCard(question: question)), subagent: question.subagent)
        case .questionResolved(let id, let answers):
            guard case .question(var card)? = row("question-\(id.raw)"), card.state == .pending else { return }
            card.state = answers.map(QuestionCard.State.answered) ?? .expired
            closeRequest(.question(card), subagent: card.question.subagent)
        case .planProposed(let plan):
            for (i, item) in items.enumerated() {
                if case .plan(var card) = item, card.state == .pending {
                    card.state = .expired
                    items[i] = .plan(card)
                }
            }
            upsert(.plan(PlanCard(plan: plan)))
            if plan.reply == .request { turnStatus = .awaitingApproval }
        case .planResolved(let id, let decision):
            guard case .plan(var card)? = row("proposed-plan-\(id)"), card.state == .pending else { return }
            card.state = decision.map(PlanCard.State.decided) ?? .expired
            closeRequest(.plan(card), subagent: nil)
        case .subagent(let subagent):
            report(subagent)
        case .todos(let list):
            todos = list
        case .contextUsage(let usage):
            contextUsage = usage
        case .rewound(let item):
            guard let index = positions[item] else { return }
            items.removeSubrange(index...)
            positions = positions.filter { $0.value < index }
            rewindNested(to: index)
            childRequests = childRequests.filter { positions[$0] != nil }
            tasks.removeAll { positions[$0] == nil }
            nextTask = nil
            rewindSubagents(to: index)
        case .notice(let text):
            // A local answer writes a user row and a notice without starting a turn.
            nextTask = nil
            upsert(.notice(id: nextID("notice"), text: text))
        case .toldAgent(let text):
            upsert(.told(id: nextID("told"), text: text))
        case .compaction(let compaction):
            upsert(.compaction(compaction))
        case .handedOff(let handoff):
            contextUsage = nil
            upsert(.handoff(id: nextID("handoff"), handoff))
        case .cleared:
            self = Transcript()
        case .unknown(let type, let raw):
            upsert(.unknown(id: nextID("unknown"), type: type, raw: raw))
        case .status(let status):
            if status == .working { beginTask() }
            // Tool progress must not hide a request from this turn.
            turnStatus = status == .working && hasTurnRequest ? .awaitingApproval : status
        case .approvalRequested(let approval):
            openRequest(.approval(ApprovalCard(approval: approval)), subagent: approval.subagent)
        case .approvalResolved(let id, let decision):
            let row = "approval-\(id.raw)"
            guard case .approval(var card)? = self.row(row), card.state == .pending else { return }
            card.state = decision.map(ApprovalCard.State.decided) ?? .expired
            closeRequest(.approval(card), subagent: card.approval.subagent)
        case .sessionStarted, .fileChange, .fastMode, .permissionMode, .rateLimits, .compactionEnded, .left:
            break
        }
    }

    /// The ids of the subagents that haven't worked for the current task.
    public var earlierSubagents: Set<String> {
        Set(subagents.lazy.map(\.id).filter { subagentHistory[$0]?.last?.task != tasks.last })
    }

    private mutating func beginTask() {
        guard let nextTask else { return }
        tasks.append(nextTask)
        self.nextTask = nil
    }

    func subagentID(_ call: String) -> String { subagentAliases[call] ?? call }

    func subagentIndex(matching report: Subagent) -> Int? {
        let id = subagentID(report.id)
        return subagents.firstIndex { $0.id == id || (report.thread != nil && $0.thread == report.thread) }
    }

    private mutating func report(_ report: Subagent) {
        var state = report
        let previous = subagentIndex(matching: report)
        if let previous {
            let original = subagents[previous]
            if original.id != report.id || (report.thread != nil && original.thread == report.thread) {
                state = original
                state.status = report.status
            } else {
                state.thread = report.thread ?? original.thread
            }
        } else if let parent = report.parentID, subagentID(parent) != parent {
            state = Subagent(id: report.id, parentID: subagentID(parent), title: report.title,
                             model: report.model, status: report.status, thread: report.thread)
        }
        if report.id != state.id { subagentAliases[report.id] = state.id }
        let prior = subagentHistory[state.id]?.last
        let task = if let prior, prior.subagent.status == .running || state.status != .running {
            prior.task
        } else {
            tasks.last
        }
        subagentHistory[state.id, default: []].append(SubagentState(subagent: state, reportedID: report.id,
                                                                    rows: items.count, task: task))
        if let previous { subagents[previous] = state } else { subagents.append(state) }

        if state.status != .running {
            let aliases = subagentAliases.compactMap { $0.value == state.id ? $0.key : nil }
            let calls = Set([state.id] + aliases)
            // One it started can work on without it.
            let running = runningCalls
            for call in calls { updateTool(call) { $0.settle(keeping: running) } }
            // A resumed conversation may lack the launch card for its subagent's tools.
            for (i, item) in items.enumerated() {
                if case .tool(var card) = item, let parent = card.call.parentID, calls.contains(parent) {
                    card.settle(keeping: running)
                    items[i] = .tool(card)
                }
            }
            expireRequests { $0.map(calls.contains) == true }
        }
    }

    private mutating func rewindNested(to rows: Int) {
        let later = nested.filter { $0.value.rows > rows }
        for root in Set(later.values.map(\.root)) {
            guard case .tool(var card)? = row(root) else { continue }
            card.remove(Set(later.keys))
            upsert(.tool(card))
        }
        nested = nested.filter { $0.value.rows <= rows && positions[$0.value.root] != nil }
    }

    private mutating func rewindSubagents(to rows: Int) {
        var kept: [Subagent] = []
        subagentAliases.removeAll()
        for subagent in subagents {
            guard var states = subagentHistory[subagent.id] else { continue }
            while let last = states.last, last.rows > rows { states.removeLast() }
            if let last = states.last {
                kept.append(last.subagent)
                subagentHistory[subagent.id] = states
                for state in states where state.reportedID != subagent.id {
                    subagentAliases[state.reportedID] = subagent.id
                }
            } else {
                subagentHistory[subagent.id] = nil
            }
        }
        subagents = kept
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
        guard let root = nested[id]?.root else {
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

    private var hasTurnRequest: Bool { pendingRequests.contains { $0.subagent == nil } }

    private mutating func openRequest(_ item: TranscriptItem, subagent: String?) {
        if subagent != nil {
            childRequests.insert(item.id)
        } else {
            turnStatus = .awaitingApproval
        }
        upsert(item)
    }

    private mutating func closeRequest(_ item: TranscriptItem, subagent: String?) {
        upsert(item)
        if subagent != nil {
            childRequests.remove(item.id)
        } else if turnStatus == .awaitingApproval && !hasTurnRequest {
            turnStatus = .working
        }
    }

    /// Every call that stands for a subagent still at work.
    private var runningCalls: Set<String> {
        let running = Set(subagents.lazy.filter { $0.status == .running }.map(\.id))
        return running.union(subagentAliases.compactMap { running.contains($0.value) ? $0.key : nil })
    }

    /// A parent turn can finish while one of its subagents is still working.
    private mutating func settleOpenRows() {
        let protectedCalls = runningCalls
        for (i, item) in items.enumerated() {
            switch item {
            case .assistant(let id, let text, true): items[i] = .assistant(id: id, text: text, isStreaming: false)
            case .reasoning(let id, let text, true): items[i] = .reasoning(id: id, text: text, isStreaming: false)
            case .tool(var card) where !protectedCalls.contains(card.call.parentID ?? ""):
                card.settle(keeping: protectedCalls)
                items[i] = .tool(card)
            case .plan(var card) where card.holdsTurn:
                card.state = .expired
                items[i] = .plan(card)
            default: break
            }
        }
        expireRequests { $0.map(protectedCalls.contains) != true }
    }

    private mutating func expireRequests(ownedBy shouldExpire: (String?) -> Bool) {
        for (i, item) in items.enumerated() {
            switch item {
            case .approval(var card) where card.state == .pending && shouldExpire(card.approval.subagent):
                card.state = .expired
                items[i] = .approval(card)
                childRequests.remove(card.id)
            case .question(var card) where card.state == .pending && shouldExpire(card.question.subagent):
                card.state = .expired
                items[i] = .question(card)
                childRequests.remove(card.id)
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

    fileprivate mutating func remove(_ calls: Set<String>) {
        children.removeAll { calls.contains($0.call.id) }
        for i in children.indices { children[i].remove(calls) }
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
