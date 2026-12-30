import Foundation

public enum HarnessKind: String, Codable, CodingKeyRepresentable, Sendable, CaseIterable {
    case claude, codex
}

/// Who answers when the agent wants to do something that needs permission. Raw values are the Claude CLI's.
public enum PermissionMode: String, Codable, Sendable, CaseIterable {
    /// The user, through an approval card.
    case `default`
    /// File edits go ahead; anything else asks.
    case acceptEdits
    /// The agent only reads and plans, then proposes the plan for approval.
    case plan
    /// The harness itself, by judging the risk.
    case auto
}

extension HarnessKind {
    /// The modes this harness offers, in picker order.
    public var permissionModes: [PermissionMode] {
        switch self {
        case .claude: PermissionMode.allCases
        case .codex: [.default, .plan, .auto]
        }
    }

    /// The mode by the name the harness's own app gives it.
    public func label(for mode: PermissionMode) -> String {
        switch (mode, self) {
        case (.default, _): "Ask first"
        case (.acceptEdits, _): "Accept edits"
        case (.plan, _): "Plan mode"
        case (.auto, .claude): "Auto mode"
        case (.auto, .codex): "Approve for me"
        }
    }

    /// Codex takes its mode with each turn, so a running turn keeps the one it started with.
    public var switchesModeMidTurn: Bool { self == .claude }
}

public struct AgentID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID
    public init(_ raw: UUID = UUID()) { self.raw = raw }
    public var description: String { raw.uuidString.lowercased() }
}

public struct Workspace: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var folder: URL
    /// An agent had this folder added for its workers, and the user has started nothing in it. nil and false both mean no.
    public internal(set) var isForWorkers: Bool?
    public var name: String { folder.lastPathComponent }
    public init(id: UUID = UUID(), folder: URL) { self.id = id; self.folder = folder }
}

/// Who chose an agent's name, which decides who may change it.
public enum NameSource: String, Codable, Sendable {
    /// Parabolic, as in "Claude 5".
    case automatic
    case agent
    case user
}

/// What persists in workspaces.json for one agent.
public struct AgentRecord: Identifiable, Hashable, Codable, Sendable {
    public let id: AgentID
    public private(set) var name: String
    /// nil only in a record saved before agents could name themselves, until the store has loaded it.
    public private(set) var nameSource: NameSource?
    /// What the agent was called before in this conversation: other agents may still write to these.
    private(set) var earlierNames: [String]?
    public var harness: HarnessKind
    public var model: String
    public var workspaceID: UUID
    /// Harness session/thread id, set once the harness reports it; used to resume.
    public var sessionID: String?
    public var createdAt: Date
    /// A reasoning effort the model lists, or nil for the model's own default.
    public var effort: String?
    /// Asks the harness for its faster tier; nil and false both mean off.
    public var fastMode: Bool?
    /// nil means `.default`.
    public var permissionMode: PermissionMode?
    /// The page the agent's browser was last on.
    public var browserURL: URL?
    /// Set while a turn that ended out of the focused pane hasn't been seen; nil and false both mean no.
    var unseen: Bool?
    /// Where the next connection's conversation comes from, until the new session reports itself.
    public var branch: SessionBranch?
    /// Other agents' messages that came mid-turn, kept here so quitting doesn't lose them. They start
    /// the next turn, and show once they do.
    var inbox: [AgentMessage]?
    /// The stopping point the agent marked, until its conversation has been compacted there.
    var compaction: PendingCompaction?
    /// Set while the task waits for a usage limit to reset.
    public internal(set) var wait: LimitWait?
    /// The current task has already moved to another harness.
    var hasSwitched: Bool?
    /// The agent that started this one, or else the first to message it. Gone once either is removed or this one is cleared.
    public internal(set) var parent: AgentID?
    /// `parent` started this agent, rather than only messaging it; nil and false both mean no.
    public internal(set) var isWorker: Bool?
    /// When its last turn started; nil before the first, and in a record saved before this was kept.
    public internal(set) var lastActive: Date?

    public init(id: AgentID = AgentID(), name: String, nameSource: NameSource = .user, harness: HarnessKind, model: String,
                workspaceID: UUID, sessionID: String? = nil, createdAt: Date = .now) {
        self.id = id; self.name = name; self.nameSource = nameSource; self.harness = harness; self.model = model
        self.workspaceID = workspaceID; self.sessionID = sessionID; self.createdAt = createdAt
    }

    /// Works out who named an agent whose record doesn't say.
    mutating func settleNameSource() {
        guard nameSource == nil else { return }
        nameSource = HarnessKind.allCases.contains { $0.number(inAutomaticName: name) != nil } ? .automatic : .user
    }

    mutating func rename(to name: String, by source: NameSource) {
        if name != self.name { earlierNames = (earlierNames ?? []).filter { $0 != name } + [self.name] }
        self.name = name
        nameSource = source
    }

    /// Both at once: one that stayed a worker would become the worker of whoever messages it next.
    mutating func leaveParent() {
        parent = nil
        isWorker = nil
    }

    /// For when the conversation is over. A name the agent gave it stays until the next one gets its own.
    mutating func forgetNames() {
        earlierNames = nil
        if nameSource == .agent { nameSource = .automatic }
    }
}

extension HarnessKind {
    func automaticName(_ number: Int) -> String { "\(displayName) \(number)" }

    /// The 5 of "Claude 5"; nil for a name Parabolic wouldn't have made up.
    func number(inAutomaticName name: String) -> Int? {
        name.split(separator: " ").last.flatMap { Int($0) }.flatMap { automaticName($0) == name ? $0 : nil }
    }
}

public enum AgentStatus: String, Codable, Sendable {
    case idle, working, awaitingApproval, finished, error
    /// Stopped by a usage limit, and going on once one resets.
    case waitingForReset

    /// A turn is in flight, so a message steers it and the composer offers Stop.
    public var isMidTurn: Bool { self == .working || self == .awaitingApproval || self == .waitingForReset }
}

public struct SessionRef: Hashable, Codable, Sendable {
    public let id: String
    public init(id: String) { self.id = id }
}

/// Where a new connection's conversation comes from: a copy of another session's history.
public struct SessionBranch: Hashable, Codable, Sendable {
    public let from: SessionRef
    /// The checkpoint the copy ends at; nil copies the whole history.
    public let upTo: String?
    public init(from: SessionRef, upTo: String? = nil) { self.from = from; self.upTo = upTo }
}

public struct ToolCall: Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    /// Raw input JSON as the harness sent it.
    public let inputJSON: String
    /// One-line human summary (a path, a command), computed by the harness so views stay harness-agnostic.
    public let summary: String
    /// The call of the subagent that made this one; nil for the agent's own calls.
    public let parentID: String?
    public init(id: String, name: String, inputJSON: String, summary: String, parentID: String? = nil) {
        self.id = id; self.name = name; self.inputJSON = inputJSON; self.summary = summary; self.parentID = parentID
    }
}

public struct ToolResult: Hashable, Codable, Sendable {
    public let output: String
    public let isError: Bool
    public init(output: String, isError: Bool) { self.output = output; self.isError = isError }
}

/// An agent that a harness runs inside another's conversation, with no pane or record of its own.
public struct Subagent: Identifiable, Hashable, Codable, Sendable {
    public enum Status: String, Codable, Sendable { case running, completed, failed, stopped }

    /// The tool call that started it.
    public let id: String
    /// The call of the subagent that started this one; nil when the agent itself did.
    public let parentID: String?
    public var title: String
    /// nil until the harness names it.
    public var model: String?
    public var status: Status
    /// The harness's own name for it, which stays the same when a later process gives it more work by another call.
    public var thread: String?

    public init(id: String, parentID: String? = nil, title: String, model: String? = nil, status: Status = .running,
                thread: String? = nil) {
        self.id = id; self.parentID = parentID; self.title = title; self.model = model; self.status = status; self.thread = thread
    }
}

public struct ApprovalID: Hashable, Codable, Sendable {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
}

/// A request to run something the harness won't run unasked. `summary` is one line (a command, a
/// path); `detail` is the full input when it carries more than the summary shows; `note` is the
/// agent's own description or the harness's reason.
public struct Approval: Hashable, Codable, Sendable {
    public let id: ApprovalID
    public let tool: String
    public let summary: String
    public let detail: String?
    public let note: String?
    /// What allowing for the session would grant; nil when the harness has no such answer.
    public internal(set) var grant: Grant?
    /// The tool call this alone lets run. nil when a denial wouldn't stop the whole call, or the harness doesn't say.
    public let call: String?
    /// The subagent that asks, by the call that started it; nil when the agent itself does. A subagent's
    /// request outlives its agent's turn.
    public internal(set) var subagent: String?
    public init(id: ApprovalID, tool: String, summary: String, detail: String? = nil, note: String? = nil, grant: Grant? = nil,
                call: String? = nil, subagent: String? = nil) {
        self.id = id; self.tool = tool; self.summary = summary; self.detail = detail; self.note = note; self.grant = grant
        self.call = call; self.subagent = subagent
    }
}

public enum ApprovalDecision: String, Codable, Sendable {
    case allowOnce, allowForSession, deny
}

public struct TurnSummary: Hashable, Codable, Sendable {
    public let finalText: String
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let costUSD: Double?
    public let durationMs: Int?
    public let interrupted: Bool
    /// Where the conversation stood when the turn ended, for a branch that keeps only up to here.
    public let checkpoint: String?
    /// nil for a turn whose end finished the agent's work.
    public let role: Role?

    public enum Role: String, Codable, Sendable {
        /// The agent stopped to have its conversation compacted, and goes on afterwards.
        case pause
        /// The turn was that compaction.
        case compaction
    }

    public init(finalText: String, inputTokens: Int? = nil, outputTokens: Int? = nil,
                costUSD: Double? = nil, durationMs: Int? = nil, interrupted: Bool = false, checkpoint: String? = nil,
                role: Role? = nil) {
        self.finalText = finalText; self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.costUSD = costUSD; self.durationMs = durationMs; self.interrupted = interrupted; self.checkpoint = checkpoint
        self.role = role
    }

    func with(role: Role) -> TurnSummary {
        TurnSummary(finalText: finalText, inputTokens: inputTokens, outputTokens: outputTokens, costUSD: costUSD,
                    durationMs: durationMs, interrupted: interrupted, checkpoint: checkpoint, role: role)
    }
}

/// A file the user attached to a message.
public struct Attachment: Hashable, Codable, Sendable {
    public let url: URL
    /// Sent as an image the model sees; any other file is named by its path.
    public var isImage: Bool
    public init(url: URL, isImage: Bool? = nil) {
        self.url = url
        self.isImage = isImage ?? Self.imageTypes.keys.contains(url.pathExtension.lowercased())
    }

    /// The image types both harnesses take, by extension.
    static let imageTypes = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]
}

/// How full the model's context window is.
public struct ContextUsage: Hashable, Codable, Sendable {
    public let usedTokens: Int
    /// nil when the harness doesn't say.
    public let windowTokens: Int?
    public init(usedTokens: Int, windowTokens: Int?) { self.usedTokens = usedTokens; self.windowTokens = windowTokens }

    /// From 0 to 1; nil without a window size.
    public var fraction: Double? {
        windowTokens.flatMap { $0 > 0 ? min(Double(usedTokens) / Double($0), 1) : nil }
    }
}

/// One entry of the agent's own checklist.
public struct TodoItem: Hashable, Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case pending, inProgress, completed }
    public let id: String
    public var title: String
    public var status: Status
    public init(id: String, title: String, status: Status = .pending) { self.id = id; self.title = title; self.status = status }
}

/// Questions the agent asks the user, each with options to pick from.
public struct Question: Hashable, Codable, Sendable {
    /// The request the answers go back to.
    public let id: ApprovalID
    public let items: [Item]
    /// The subagent that asks, as in `Approval`.
    public internal(set) var subagent: String?

    public struct Item: Hashable, Codable, Sendable {
        public let id: String
        /// A short label for the question.
        public let header: String
        public let prompt: String
        public let options: [Option]
        public let multiSelect: Bool
        /// The user may type an answer of their own.
        public let allowsOther: Bool
        public init(id: String, header: String, prompt: String, options: [Option], multiSelect: Bool = false, allowsOther: Bool = true) {
            self.id = id; self.header = header; self.prompt = prompt; self.options = options
            self.multiSelect = multiSelect; self.allowsOther = allowsOther
        }
    }

    public struct Option: Hashable, Codable, Sendable {
        public let label: String
        public let detail: String
        public init(label: String, detail: String = "") { self.label = label; self.detail = detail }
    }

    public init(id: ApprovalID, items: [Item], subagent: String? = nil) { self.id = id; self.items = items; self.subagent = subagent }
}

/// Item id to the labels picked, or the text the user typed.
public typealias QuestionAnswers = [String: [String]]

/// A plan the agent wants approved before it carries it out.
public struct ProposedPlan: Hashable, Codable, Sendable {
    public let id: String
    /// Markdown.
    public let text: String
    public let reply: Reply

    public enum Reply: Hashable, Codable, Sendable {
        /// The harness is waiting on the decision.
        case request
        /// The turn is over; approving leaves plan mode and sends this message.
        case message(String)
    }

    public init(id: String, text: String, reply: Reply) { self.id = id; self.text = text; self.reply = reply }
}

public enum PlanDecision: String, Codable, Sendable {
    case approve, keepPlanning
}

/// One of the account's usage limits, as the harness last reported it.
public struct RateLimitWindow: Hashable, Codable, Sendable {
    /// The harness's name for the window, such as `five_hour`.
    public let name: String
    /// The same for people, such as "5-hour".
    public let title: String
    /// From 0 to 1.
    public let utilization: Double
    public let resetsAt: Date?
    public let isLimited: Bool
    /// The limit is one model's, so the rest go on without it; nil means no.
    public let coversOneModel: Bool?
    public init(name: String, title: String, utilization: Double, resetsAt: Date?, isLimited: Bool, coversOneModel: Bool? = nil) {
        self.name = name; self.title = title; self.utilization = utilization; self.resetsAt = resetsAt; self.isLimited = isLimited
        self.coversOneModel = coversOneModel
    }

    /// The window has started over since the reading, so its utilization no longer holds.
    public func hasReset(by date: Date) -> Bool { resetsAt.map { $0 <= date } ?? false }
}

/// The normalized event model. Nothing above the harness boundary sees CLI JSON.
public enum AgentEvent: Hashable, Codable, Sendable {
    case sessionStarted(SessionRef, model: String)
    /// `attachments` is optional so logs written before attachments existed still decode.
    case userMessage(id: String, text: String, attachments: [Attachment]? = nil)
    case assistantDelta(id: String, text: String)
    case assistantMessage(id: String, text: String)
    case reasoningDelta(id: String, text: String)
    case reasoningMessage(id: String, text: String)
    case toolStarted(ToolCall)
    case toolOutput(id: String, chunk: String)
    case toolFinished(id: String, result: ToolResult)
    case fileChange(id: String, path: String, diff: String?)
    /// A subagent as it now stands, each time that changes. Its call can have returned long before it
    /// finishes, and it can outlive the turn that started it.
    case subagent(Subagent)
    case approvalRequested(Approval)
    /// The user's answer, or nil when the request lapsed unanswered (the turn ended, the harness withdrew it).
    case approvalResolved(id: ApprovalID, decision: ApprovalDecision?)
    case questionAsked(Question)
    /// nil when the user declined, or the question lapsed unanswered.
    case questionResolved(id: ApprovalID, answers: QuestionAnswers?)
    case planProposed(ProposedPlan)
    /// nil when the plan lapsed undecided.
    case planResolved(id: String, decision: PlanDecision?)
    /// The agent's whole checklist, each time it changes.
    case todos([TodoItem])
    case contextUsage(ContextUsage)
    /// All of the account's usage limits, each time any is reported.
    case rateLimits([RateLimitWindow])
    /// The conversation went back to before this user message: it and every row after it are gone.
    case rewound(toItem: String)
    case turnCompleted(TurnSummary)
    case turnFailed(String)
    /// The turn failed because the account is out of usage, until `resetsAt` if the harness said.
    case limitReached(String, resetsAt: Date? = nil)
    /// The rows after this are another harness's.
    case handedOff(Handoff)
    case status(AgentStatus)
    /// Reported at session start when fast mode is on, or was asked for and refused.
    case fastMode(FastModeStatus)
    /// The harness changed its permission mode on its own, or refused a change, and why if it said.
    case permissionMode(PermissionMode, reason: String?)
    /// Something to tell the user that no agent said.
    case notice(String)
    /// Something Parabolic told the agent on its own account.
    case toldAgent(String)
    /// A compaction the agent marked a stopping point for, as it now stands, each time that changes.
    case compaction(Compaction)
    /// How a compaction the harness was asked for went. The next turn end is the compaction's own.
    case compactionEnded(CompactionResult)
    /// The user left this conversation for another, with the agent on this harness and model.
    case left(HarnessKind, model: String)
    /// The conversation starts over: the rows before this are history, kept only in the log.
    case cleared
    /// An event the parser did not recognize, kept raw so protocol drift is visible.
    case unknown(type: String, raw: String)

    /// Streaming deltas are rebuilt from the final message; they are not persisted.
    public var isPersisted: Bool {
        switch self {
        case .assistantDelta, .reasoningDelta, .toolOutput, .fastMode, .permissionMode, .rateLimits, .compactionEnded: false
        default: true
        }
    }
}

public struct AgentConfig: Sendable {
    public let agentID: AgentID
    public let folder: URL
    public let model: String
    /// Non-nil resumes this harness session instead of starting a new one.
    public let resume: SessionRef?
    /// Non-nil starts a new session from a copy of this history, instead of resuming or starting empty.
    public let branch: SessionBranch?
    public let effort: String?
    public let fastMode: Bool
    public let permissionMode: PermissionMode
    /// nil when the bridge isn't running.
    public let bridge: BridgeAccess?
    public init(agentID: AgentID, folder: URL, model: String, resume: SessionRef?, branch: SessionBranch? = nil,
                effort: String? = nil, fastMode: Bool = false, permissionMode: PermissionMode = .default,
                bridge: BridgeAccess? = nil) {
        self.agentID = agentID; self.folder = folder; self.model = model; self.resume = resume; self.branch = branch
        self.effort = effort; self.fastMode = fastMode; self.permissionMode = permissionMode
        self.bridge = bridge
    }
}

/// One model a harness offers, as the harness itself lists it.
public struct ModelOption: Hashable, Sendable, Identifiable {
    /// What the harness takes as its model argument.
    public let id: String
    public let displayName: String
    public let detail: String?
    public let isDefault: Bool
    /// Older or rarer models, listed apart from the main ones.
    public let isOverflow: Bool
    public let efforts: [String]
    public let defaultEffort: String?
    public let supportsFastMode: Bool

    public init(id: String, displayName: String, detail: String? = nil, isDefault: Bool = false,
                isOverflow: Bool = false, efforts: [String] = [], defaultEffort: String? = nil,
                supportsFastMode: Bool = false) {
        self.id = id; self.displayName = displayName; self.detail = detail; self.isDefault = isDefault
        self.isOverflow = isOverflow; self.efforts = efforts; self.defaultEffort = defaultEffort
        self.supportsFastMode = supportsFastMode
    }
}

extension ModelOption {
    /// The effort `delta` levels from `current`, held at the ends. Default steps from the model's own
    /// level; when the harness doesn't name that level, Default sits below the lowest, so stepping down returns to it.
    public func effort(steppingFrom current: String?, by delta: Int) -> String? {
        guard !efforts.isEmpty else { return current }
        let floor = defaultEffort.flatMap(efforts.firstIndex(of:)) == nil ? -1 : 0
        let base = (current ?? defaultEffort).flatMap(efforts.firstIndex(of:)) ?? -1
        let next = min(max(base + delta, floor), efforts.count - 1)
        return next < 0 ? nil : efforts[next]
    }
}

/// Whether the harness is running its faster tier, and if it can't, why in words.
public struct FastModeStatus: Hashable, Codable, Sendable {
    public let isOn: Bool
    public let unavailableReason: String?
    public init(isOn: Bool, unavailableReason: String? = nil) {
        self.isOn = isOn; self.unavailableReason = unavailableReason
    }
}

public struct UserInput: Hashable, Codable, Sendable {
    public let text: String
    public let attachments: [Attachment]
    public init(text: String, attachments: [Attachment] = []) { self.text = text; self.attachments = attachments }

    /// Several messages sent as one.
    init(joining inputs: [UserInput]) {
        self.init(text: inputs.map(\.text).joined(separator: "\n\n"), attachments: inputs.flatMap(\.attachments))
    }
}

public enum HarnessAction: Hashable, Sendable {
    /// `notes` is what the agent has to remember of the conversation.
    case compact(notes: String? = nil)
    /// Reviews the uncommitted changes, or whatever the instructions name.
    case review(instructions: String?)
    case setPermissionMode(PermissionMode)
    /// Takes effect from the next turn, in the same conversation.
    case setModel(String)
    /// nil returns to the model's own default.
    case setEffort(String?)
    case rename(String)
}

public protocol Harness: Sendable {
    var kind: HarnessKind { get }
    func start(_ config: AgentConfig) async throws -> SessionRef?
    func send(_ input: UserInput) async throws
    /// Adds text to the turn under way. False, with nothing sent, when there is none that will still read it.
    func addToTurn(_ text: String) async throws -> Bool
    func interrupt() async throws
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws
    /// nil declines to answer.
    func answer(_ question: ApprovalID, _ answers: QuestionAnswers?) async throws
    /// For a plan the harness is waiting on; a no-op for one it isn't.
    func respond(toPlan id: String, _ decision: PlanDecision) async throws
    func perform(_ action: HarnessAction) async throws
    /// Whether the agent itself made a call to Parabolic, and not a subagent of its. False when that can't be told.
    func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool
    /// Asks how much of the account's limits is used, also mid-turn. No answer is no failure.
    func refreshLimits() async
    /// Terminates the underlying process. Idempotent.
    func stop() async
    var events: AsyncStream<AgentEvent> { get }
}
