import Foundation
import Observation

public enum AgentStep: Sendable { case next, previous }

/// Live state for one agent: its record, transcript, and harness connection.
@MainActor @Observable
public final class AgentSession: Identifiable {
    public let id: AgentID
    public internal(set) var record: AgentRecord
    public internal(set) var transcript = Transcript()
    /// Files the agent has written since launch, counted so views can refresh what shows them.
    public private(set) var fileChanges = 0
    public var status: AgentStatus { transcript.status }
    public var permissionMode: PermissionMode { record.permissionMode ?? .default }
    /// What the running session said about fast mode; nil until it starts, or when it's simply off.
    public private(set) var fastModeStatus: FastModeStatus?
    /// A turn ended while this agent wasn't in the focused pane, and it hasn't been focused since.
    public internal(set) var hasUnseenResult: Bool {
        get { record.unseen == true }
        set { record.unseen = newValue ? true : nil }
    }
    /// The last row anyone asked to see.
    public internal(set) var rowReveal: RowReveal?
    /// No transcript has shown it yet.
    @ObservationIgnored var hasNewReveal = false
    /// What the list of earlier conversations is searched for; nil while it's closed.
    public var conversationSearch: String?
    /// The pane's Find bar.
    public let find = TranscriptFind()

    /// A running harness plus a token, so a late exit or queued call from a replaced harness
    /// can't act on its successor.
    private struct Connection: Sendable {
        let token = UUID()
        let harness: any Harness
        let resuming: Bool
        /// Whether the agent got the tool that marks a stopping point.
        let offersMark: Bool
    }

    @ObservationIgnored public let folder: URL
    @ObservationIgnored let log: EventLog
    @ObservationIgnored private let makeHarness: @Sendable (HarnessKind) -> any Harness
    @ObservationIgnored let recordChanged: @MainActor () -> Void
    @ObservationIgnored private let isFocused: @MainActor (AgentID) -> Bool
    @ObservationIgnored private let alert: @MainActor (AgentAlert) -> Void
    @ObservationIgnored private let bridge: @MainActor (AgentRecord) -> BridgeAccess?
    @ObservationIgnored private let turnFinished: @MainActor (AgentSession, TurnSummary) -> Void
    @ObservationIgnored private let pulse: @MainActor (_ from: AgentTreeNode.ID, _ to: AgentTreeNode.ID) -> Void
    @ObservationIgnored private let limitsReported: @MainActor (HarnessKind, [RateLimitWindow]) -> Void
    @ObservationIgnored let limits: @MainActor (HarnessKind) -> UsageReading?
    @ObservationIgnored let limitDisplay: @MainActor () -> LimitDisplay
    @ObservationIgnored let context: FailoverContext
    /// The size from which a conversation counts as long; nil when the user has turned smart compaction off.
    @ObservationIgnored let compactionLimit: @MainActor () -> Int?
    @ObservationIgnored var compactionRun: CompactionRun?
    /// This turn has had its reminder to compact.
    @ObservationIgnored var hasReminded = false
    /// The user stopped the turn, which hasn't ended yet.
    @ObservationIgnored var isStopping = false
    /// What takes a task past a usage limit, while no harness runs it.
    @ObservationIgnored var failover: Task<Void, Never>?
    @ObservationIgnored private var connection: Connection? {
        didSet { if connection == nil { stopSubagents() } }
    }
    /// Tail of the serial queue of harness calls; start must land before the first send.
    @ObservationIgnored private var queueTail: Task<Void, Never>?
    /// Whether the current connection has reported its session yet.
    @ObservationIgnored private var sessionConfirmed = false
    /// A sent turn hasn't ended yet, so its end is still news.
    @ObservationIgnored private var awaitingTurnEnd = false
    /// Messages sent during a turn that can't be steered, which start the next one; nil while turns can.
    @ObservationIgnored var held: [UserInput]?
    /// How many passes between agents led to the current turn, or to the last one between turns; 0
    /// when the user had a part in it.
    var hops = 0
    /// The agents whose messages started that turn.
    var senders: Set<AgentID> = []
    /// When that turn started, or the user joined it.
    private(set) var turnStart = Date.distantPast
    @ObservationIgnored let permissions = BridgePermissions()
    /// Mode switches the harness hasn't confirmed yet, oldest first.
    @ObservationIgnored private var unconfirmedModes: [PermissionMode] = []

    init(record: AgentRecord, folder: URL, log: EventLog,
         makeHarness: @escaping @Sendable (HarnessKind) -> any Harness,
         recordChanged: @escaping @MainActor () -> Void,
         isFocused: @escaping @MainActor (AgentID) -> Bool,
         alert: @escaping @MainActor (AgentAlert) -> Void,
         bridge: @escaping @MainActor (AgentRecord) -> BridgeAccess?,
         turnFinished: @escaping @MainActor (AgentSession, TurnSummary) -> Void,
         pulse: @escaping @MainActor (_ from: AgentTreeNode.ID, _ to: AgentTreeNode.ID) -> Void,
         limitsReported: @escaping @MainActor (HarnessKind, [RateLimitWindow]) -> Void,
         limits: @escaping @MainActor (HarnessKind) -> UsageReading?,
         limitDisplay: @escaping @MainActor () -> LimitDisplay,
         failover context: FailoverContext,
         compactionLimit: @escaping @MainActor () -> Int?) {
        self.id = record.id
        self.record = record
        self.folder = folder
        self.log = log
        self.makeHarness = makeHarness
        self.recordChanged = recordChanged
        self.isFocused = isFocused
        self.alert = alert
        self.bridge = bridge
        self.turnFinished = turnFinished
        self.pulse = pulse
        self.limitsReported = limitsReported
        self.limits = limits
        self.limitDisplay = limitDisplay
        self.context = context
        self.compactionLimit = compactionLimit
        transcript = Transcript(replaying: log.read(folder: folder.path))
        if record.wait == nil { restoreCompaction() }
        // Replaying a turn that quitting cut short is not news.
        abandonTurn("Interrupted: Parabolic quit during this turn.", notify: false)
        stopSubagents()
        if let wait = record.wait {
            held = wait.unsent
            hops = wait.hops ?? 0
            senders = wait.senders ?? []
            if status != .waitingForReset { ingest(.status(.waitingForReset)) }
        } else if status == .waitingForReset {
            ingest(.status(.idle))
        }
    }

    /// Starts (or resumes) the harness if needed, then sends the text as a user message. Mid-turn,
    /// the harness folds the message into the running turn (steering).
    public func send(_ text: String, attachments: [Attachment] = []) {
        ingest(.userMessage(id: UUID().uuidString, text: text, attachments: attachments.isEmpty ? nil : attachments))
        let input = UserInput(text: text, attachments: attachments)
        if held != nil, status.isMidTurn {
            held?.append(input)
            keepUnsent(input)
            if record.wait != nil {
                record.wait?.unsent.append(input)
                if canContinue { continueTurn() } else { joinWait() }
            }
        } else {
            runTurn { try await $0.send(input) }
        }
    }

    /// Takes another agent's message as a user message, now or, mid-turn, once the turn ends: unlike
    /// the user, another agent doesn't get to steer. Returns whether it went at once.
    @discardableResult
    func deliver(_ message: AgentMessage) -> Bool {
        record.inbox = (record.inbox ?? []) + [message]
        recordChanged()
        releaseWaiting()
        return record.inbox == nil
    }

    /// Runs a command's turn; the transcript shows what the user typed to ask for it.
    func startTurn(showing typed: String, canSteer: Bool, _ call: @escaping @Sendable (any Harness) async throws -> Void) {
        ingest(.userMessage(id: UUID().uuidString, text: typed))
        runTurn(canSteer: canSteer, call)
    }

    /// `continuing` goes on with the task a usage limit stopped, rather than starting another.
    func runTurn(canSteer: Bool = true, hops: Int = 0, senders: Set<AgentID> = [], continuing: Bool = false,
                 _ call: @escaping @Sendable (any Harness) async throws -> Void) {
        awaitingTurnEnd = true
        self.hops = hops
        // Steering a turn, or going on with it, doesn't change who started it.
        if !status.isMidTurn { self.senders = senders }
        turnStart = .now
        record.lastActive = turnStart
        if !continuing { record.hasSwitched = nil }
        recordChanged()
        held = canSteer ? nil : []
        ingest(.status(.working))
        let connection = connect()
        enqueue(on: connection) { try await call(connection.harness) }
    }

    /// Between turns, sends what had to wait for the last one to end.
    func releaseWaiting() {
        guard !status.isMidTurn, !advanceCompaction() else { return }
        let typed = held ?? [], inbox = takeInbox()
        let messages = typed + inbox.map { UserInput(text: $0.text) }
        held = nil
        guard !messages.isEmpty else { return }
        // A turn the user had a part in starts the count again.
        let input = UserInput(joining: messages)
        let passed = typed.isEmpty ? inbox : []
        runTurn(hops: passed.map(\.hops).max() ?? 0, senders: Set(passed.compactMap(\.sender))) { try await $0.send(input) }
    }

    /// Other agents' waiting messages, which show from now on.
    func takeInbox() -> [AgentMessage] {
        guard let inbox = record.inbox else { return [] }
        inbox.forEach { ingest(.userMessage(id: UUID().uuidString, text: $0.text)) }
        record.inbox = nil
        recordChanged()
        return inbox
    }

    /// Ends the turn these agents started, and drops what they still have waiting here.
    func stopWork(from senders: Set<AgentID>) {
        if let inbox = record.inbox {
            let kept = inbox.filter { !($0.sender.map(senders.contains) ?? false) }
            if kept != inbox {
                record.inbox = kept.isEmpty ? nil : kept
                recordChanged()
            }
        }
        if status.isMidTurn, !self.senders.isDisjoint(with: senders) { interrupt() }
    }

    func note(_ text: String) { ingest(.notice(text)) }

    /// Answers a command without starting a turn.
    func answer(_ typed: String, _ notice: String) {
        ingest(.userMessage(id: UUID().uuidString, text: typed))
        ingest(.notice(notice))
    }

    /// Starts a new session in place: the agent forgets the conversation and the transcript empties,
    /// ending any running turn. The old events stay in the log, so the conversation can be reopened.
    public func clear() {
        leaveConversation()
        ingest(.cleared)
        // Their senders were told these would arrive.
        releaseWaiting()
    }

    /// Detaches the agent from its conversation, before another takes its place.
    func leaveConversation() {
        dropConnection()
        endWait()
        awaitingTurnEnd = false
        abandonCompaction()
        compactionRun = nil
        abandonTurn("Stopped: the conversation was cleared during this turn.", notify: false)
        if !transcript.items.isEmpty { ingest(.left(record.harness, model: record.model)) }
        record.sessionID = nil
        record.branch = nil
        record.leaveParent()
        record.forgetNames()
        // Before the save, which keeps it.
        hasUnseenResult = false
        recordChanged()
        fastModeStatus = nil
        permissions.forget()
        hops = 0
        senders = []
    }

    public var canSetPermissionMode: Bool { !status.isMidTurn || record.harness.switchesModeMidTurn }

    /// Takes effect without restarting the agent.
    public func setPermissionMode(_ mode: PermissionMode) {
        guard mode != permissionMode, canSetPermissionMode, record.harness.permissionModes.contains(mode) else { return }
        remember(mode)
        guard let connection else { return }
        unconfirmedModes.append(mode)
        enqueue(on: connection) { try await connection.harness.perform(.setPermissionMode(mode)) }
    }

    private func remember(_ mode: PermissionMode) {
        record.permissionMode = mode == .default ? nil : mode
        recordChanged()
    }

    /// The page its browser is on, to open again after a relaunch.
    public func remember(page url: URL) {
        permissions.moved(to: WebSite(url))
        guard record.browserURL != url else { return }
        record.browserURL = url
        recordChanged()
    }

    public func respond(to approval: ApprovalID, _ decision: ApprovalDecision) {
        // Without a grant the harness sends a plain allow, so that is what the record says.
        let decision = decision == .allowForSession && transcript.approval(approval)?.offersSession == false ? .allowOnce : decision
        // One of Parabolic's own, which the harness knows nothing of.
        let isOurs = permissions.answer(approval, decision)
        ingest(.approvalResolved(id: approval, decision: decision))
        if !isOurs, let connection {
            enqueue(on: connection) { try await connection.harness.respond(to: approval, decision) }
        }
        releaseWaiting()
    }

    public func answer(question id: ApprovalID, _ answers: QuestionAnswers?) {
        ingest(.questionResolved(id: id, answers: answers))
        if let connection {
            enqueue(on: connection) { try await connection.harness.answer(id, answers) }
        }
        releaseWaiting()
    }

    /// A plan the harness waits on gets the decision. One proposed as its turn ended is carried out
    /// by a message, out of plan mode; keeping on planning leaves the next message to the user.
    public func respond(toPlan id: String, _ decision: PlanDecision) {
        let plan = transcript.items.lazy.compactMap { item -> PlanCard? in
            if case .plan(let card) = item, card.plan.id == id { card } else { nil }
        }.first
        guard let plan, plan.state == .pending else { return }
        ingest(.planResolved(id: id, decision: decision))
        switch plan.plan.reply {
        case .request:
            guard let connection else { return }
            if decision == .approve {
                // The harness leaves plan mode itself and says so, which is no news to the user.
                remember(.default)
                unconfirmedModes.append(.default)
            }
            enqueue(on: connection) { try await connection.harness.respond(toPlan: id, decision) }
        case .message(let text):
            guard decision == .approve else { return }
            setPermissionMode(.default)
            send(text)
        }
    }

    /// Model and effort take effect from the next turn, in the same conversation. Fast mode is a
    /// launch setting, so it takes a new process that resumes the conversation. Between turns only:
    /// a running turn keeps what it started with.
    public func setModel(_ model: String) { reconfigure { $0.model = model } }
    public func setEffort(_ effort: String?) { reconfigure { $0.effort = effort } }
    public func setFastMode(_ on: Bool) { reconfigure { $0.fastMode = on ? true : nil } }

    func reconfigure(_ change: (inout AgentRecord) -> Void) {
        var updated = record
        change(&updated)
        guard updated != record, !status.isMidTurn else { return }
        let before = record
        record = updated
        recordChanged()
        guard let connection else { return }
        if updated.fastMode != before.fastMode { return dropConnection() }
        if updated.model != before.model {
            let model = updated.model
            enqueue(on: connection) { try await connection.harness.perform(.setModel(model)) }
        }
        if updated.effort != before.effort {
            let effort = updated.effort
            enqueue(on: connection) { try await connection.harness.perform(.setEffort(effort)) }
        }
    }

    /// The user's own choice holds even when it's the name the agent already has.
    public func rename(_ name: String, by source: NameSource = .user) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNew = name != record.name
        guard !name.isEmpty, isNew || source != record.nameSource else { return }
        record.rename(to: name, by: source)
        recordChanged()
        guard isNew, let connection else { return }
        enqueue(on: connection) { try await connection.harness.perform(.rename(name)) }
    }

    /// Takes the conversation back to before a message of the user's, and returns the message's text.
    /// The next send continues from the end of the turn before it, or starts over when there was none.
    /// nil mid-turn, or for a row that isn't the user's.
    public func rewind(to userItemID: String) -> String? {
        guard !status.isMidTurn, let index = transcript.items.firstIndex(where: { $0.id == userItemID }),
              case .user(_, let text, _) = transcript.items[index] else { return nil }
        let lastTurn = transcript.items[..<index].lazy.reversed().compactMap { item -> TurnSummary? in
            if case .turnEnd(_, let summary) = item { summary } else { nil }
        }.first
        let source = record.sessionID.map(SessionRef.init(id:)) ?? record.branch?.from
        // Checkpoints from before a handoff belong to the other harness's session.
        if let handoff = transcript.items.lastIndex(where: { if case .handoff = $0 { true } else { false } }),
           !transcript.items[..<index].dropFirst(handoff).contains(where: { if case .turnEnd = $0 { true } else { false } }) {
            note("This conversation can't go back past the switch to \(record.harness.displayName), which doesn't have the part before it.")
            return nil
        }
        if let checkpoint = lastTurn?.checkpoint, let source {
            record.branch = SessionBranch(from: source, upTo: checkpoint)
        } else {
            record.branch = nil
            record.sessionID = nil
        }
        recordChanged()
        dropConnection()
        compactionRun = nil
        held = nil
        ingest(.rewound(toItem: userItemID))
        // One that finished after the cut is back as it was before, but its harness has gone.
        stopSubagents()
        return text
    }

    /// Stops the harness; the next turn starts a new one.
    func dropConnection() {
        // On the call queue, so the next send's start waits for this stop: both name the same
        // session, and a late stop would detach the new harness from it.
        let harness = connection?.harness
        connection = nil
        let previous = queueTail
        queueTail = Task {
            await previous?.value
            await harness?.stop()
        }
    }

    /// Whether `interrupt` has a turn or a subagent to stop. A subagent can outlast the turn that started it.
    public var canStop: Bool { status.isMidTurn || transcript.hasRunningSubagent }

    public func interrupt() {
        guard !isBetweenHarnesses else { return giveUp("Stopped waiting for a usage limit to reset.") }
        isStopping = [.working, .awaitingApproval].contains(transcript.turnStatus)
        dropNextStep()
        withdrawRequests()
        guard let connection else { return }
        enqueue(on: connection) { try await connection.harness.interrupt() }
    }

    var isOfferedMark: Bool { connection?.offersMark == true }

    /// Tells the agent something of Parabolic's own, in the turn under way or not at all.
    func tellAgent(_ text: String, whenDropped: @escaping @MainActor () -> Void) {
        guard let connection else { return }
        enqueue(on: connection) { [weak self] in
            if try await connection.harness.addToTurn(text) { await self?.ingest(.toldAgent(text)) } else { await whenDropped() }
        }
    }

    func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool { await connection?.harness.isOwnCall(origin) ?? false }

    func refreshLimits() async { await connection?.harness.refreshLimits() }

    func disconnect() async {
        failover?.cancel()
        failover = nil
        withdrawRequests()
        let harness = connection?.harness
        connection = nil
        await harness?.stop()
    }

    private func connect() -> Connection {
        if let connection { return connection }
        let branch = record.branch
        let resume = branch == nil ? record.sessionID.map(SessionRef.init(id:)) : nil
        let bridge = bridge(record)
        let connection = Connection(harness: makeHarness(record.harness), resuming: resume != nil || branch != nil,
                                    offersMark: bridge?.tools.contains(.readyToCompact) == true)
        self.connection = connection
        sessionConfirmed = false
        let config = AgentConfig(agentID: id, folder: folder, model: record.model, resume: resume, branch: branch,
                                 effort: record.effort, fastMode: record.fastMode == true,
                                 permissionMode: permissionMode, bridge: bridge)
        fastModeStatus = nil
        unconfirmedModes = []
        Task { [weak self] in
            for await event in connection.harness.events { self?.receive(event, on: connection.token) }
            self?.ended(connection.token)
        }
        enqueue(on: connection) { _ = try await connection.harness.start(config) }
        return connection
    }

    /// A stopped or replaced harness can still have events in flight; they belong to no one now.
    private func receive(_ event: AgentEvent, on token: UUID) {
        guard connection?.token == token else { return }
        if case .sessionStarted = event { sessionConfirmed = true }
        if case .fastMode(let status) = event { fastModeStatus = status }
        if case .permissionMode(let mode, let reason) = event { harnessReports(mode, reason) }
        if case .rateLimits(let windows) = event { limitsReported(record.harness, windows) }
        if followCompaction(event) { return }
        let (event, isQuiet) = settleMark(event)
        // Between turns there is no task to carry on.
        if case .limitReached(let message, let reset) = event, status.isMidTurn {
            stoppedOnLimit(message, resetsAt: reset)
            return
        }
        if case .subagent(let subagent) = event {
            let previous = transcript.subagentIndex(matching: subagent).map { transcript.subagents[$0].status }
            ingest(event)
            showPulse(of: subagent, after: previous)
        } else {
            ingest(event, quietly: isQuiet)
        }
        if case .turnCompleted(let turn) = event { report(turn) }
        switch event {
        case .contextUsage, .toolStarted: remindToCompact()
        default: break
        }
        // A harness that reports an error is on its way out; `ended` releases to its successor.
        if status != .error { releaseWaiting() }
    }

    /// Passes on what a turn that ended leads to beyond this agent.
    func report(_ turn: TurnSummary) { turnFinished(self, turn) }

    func awaitTurnEnd() { awaitingTurnEnd = true }
    func endAwaitedTurn() { awaitingTurnEnd = false }

    private func showPulse(of report: Subagent, after previous: Subagent.Status?) {
        guard let index = transcript.subagentIndex(matching: report), previous != report.status else { return }
        let subagent = transcript.subagents[index]
        let dot = AgentTreeNode.ID.subagent(owner: id, call: subagent.id)
        let parent = subagent.parentID.map { AgentTreeNode.ID.subagent(owner: id, call: $0) } ?? .agent(id)
        switch subagent.status {
        case .running: pulse(parent, dot)
        case .completed, .failed: pulse(dot, parent)
        case .stopped: break
        }
    }

    /// Subagents die with their harness, which can't report it then.
    private func stopSubagents() {
        for var subagent in transcript.subagents where subagent.status == .running {
            subagent.status = .stopped
            ingest(.subagent(subagent))
        }
    }

    /// The mode the harness says is in force wins over the one asked for, so the app never shows a
    /// safer or looser mode than the agent runs in.
    private func harnessReports(_ mode: PermissionMode, _ reason: String?) {
        // The answer to a switch the user has since changed again says nothing about the mode now.
        if reason != nil, unconfirmedModes.count > 1 {
            unconfirmedModes.removeFirst()
            return
        }
        if reason == nil, let answered = unconfirmedModes.firstIndex(of: mode) {
            unconfirmedModes.removeSubrange(...answered)
            return
        }
        unconfirmedModes = []
        guard mode != permissionMode else { return }
        remember(mode)
        let change = "\(record.harness.displayName) switched this agent to “\(record.harness.label(for: mode))”."
        ingest(.notice([change, reason].compactMap(\.self).joined(separator: "\n")))
    }

    private func ended(_ token: UUID) {
        guard let ending = connection, ending.token == token else { return }
        connection = nil
        compactionDied()
        if ending.resuming && !sessionConfirmed { forgetSession() }
        abandonTurn("\(record.harness.displayName) stopped during this turn.")
        releaseWaiting()
    }

    /// The harness quit before confirming the session it was asked to resume or branch from, so that
    /// session is gone; asking for it again would fail every send.
    private func forgetSession() {
        record.sessionID = nil
        record.branch = nil
        recordChanged()
        ingest(.turnFailed("Couldn't resume the earlier \(record.harness.displayName) conversation. "
                           + "Your next message starts a new one without that history."))
    }

    /// Ends a turn the harness never finished, in the log too, so no replay leaves a row running.
    private func abandonTurn(_ reason: String, notify: Bool = true) {
        guard transcript.turnStatus == .working || transcript.turnStatus == .awaitingApproval else { return }
        ingest(.turnFailed(reason), notify: notify)
        ingest(.status(.idle))
    }

    /// Runs calls in order; a call whose connection has since failed or stopped is dropped.
    private func enqueue(on connection: Connection, _ call: @escaping @Sendable () async throws -> Void) {
        let previous = queueTail
        queueTail = Task { [weak self] in
            await previous?.value
            guard self?.connection?.token == connection.token else { return }
            do { try await call() } catch { await self?.failed(error, on: connection.token) }
        }
    }

    private func failed(_ error: any Error, on token: UUID) async {
        guard connection?.token == token else { return }
        if isCompacting {
            compactionDied(String(describing: error))
        } else {
            dropMark()
            ingest(.turnFailed(String(describing: error)))
            ingest(.status(.error))
        }
        await disconnect()
        releaseWaiting()
    }

    /// `quietly` is for a turn's end that ends no work: it neither alerts nor marks the agent unread.
    func ingest(_ event: AgentEvent, notify: Bool = true, quietly: Bool = false) {
        if event.endsTurn {
            hasReminded = false
            isStopping = false
            transcript.unfinishedMessages.forEach { ingest($0) }
        }
        switch event {
        case _ where quietly: break
        case .turnCompleted, .turnFailed:
            // Without `notify` the store is still loading, and saves once it has.
            if !isFocused(id), !hasUnseenResult {
                hasUnseenResult = true
                if notify { recordChanged() }
            }
        case .limitReached:
            if notify, !isFocused(id), !hasUnseenResult {
                hasUnseenResult = true
                recordChanged()
            }
        default: break
        }
        transcript.apply(event)
        permissions.follow(transcript)
        if case .fileChange = event { fileChanges += 1 }
        if event.isPersisted { log.append(event) }
        if case .sessionStarted(let ref, _) = event, record.sessionID != ref.id || record.branch != nil {
            record.sessionID = ref.id
            record.branch = nil
            recordChanged()
        }
        guard notify, !quietly, let news = AgentAlert(event: event, agentID: id, agentName: record.name,
                                            folder: folder.lastPathComponent, pending: transcript.pendingRequests) else { return }
        // One end-of-turn alert per sent turn: a harness can report the same stop twice, and a
        // process dying under an idle agent is no turn ending.
        if news.kind != .approval {
            guard awaitingTurnEnd else { return }
            awaitingTurnEnd = false
        }
        alert(news)
    }
}

/// The registry of workspaces and agents. Persists to `root/workspaces.json` and
/// `root/sessions/<agent-id>.jsonl`.
@MainActor @Observable
public final class AgentStore {
    public private(set) var workspaces: [Workspace] = []
    public private(set) var sessions: [AgentSession] = []
    public private(set) var layout = PaneLayout()
    /// The room the panes have on screen, so one that wouldn't fit is refused before it opens. nil until measured.
    public var paneRoom: CGSize?
    /// Unsent input of every agent and new chat. Memory only.
    public let drafts = DraftStore()
    /// What the sidebar's list is narrowed to. Memory only.
    public var sidebarFilter = AgentFilter()
    /// How the sidebar sorts its folders. `workspaces` itself keeps the order they were added in.
    public var folderOrder = FolderOrder.oldestFirst {
        didSet { if folderOrder != oldValue { save() } }
    }
    /// The agent tree covers the panes. Memory only.
    public internal(set) var isTreeOpen = false {
        didSet {
            // Under the tree the focused agent was out of sight.
            if !isTreeOpen, let focused = layout.focusedAgent { session(focused)?.hasUnseenResult = false }
        }
    }
    /// Messages now on their way along the tree's lines, oldest first. Memory only.
    public internal(set) var treePulses: [AgentTreePulse] = []
    /// The agent whose removal the window is asking about.
    public var pendingRemoval: AgentID?
    /// What the right-hand panel was last asked to show; nil while it's closed. See `shownPanel`.
    var panel: SidePanel? {
        didSet {
            guard panel != oldValue else { return }
            if let panel { lastPanel = panel }
            save()
        }
    }
    @ObservationIgnored private(set) var lastPanel = SidePanel.changes
    /// The file the diff for its folder should scroll to.
    public internal(set) var revealedChange: ChangeReveal?
    public let usage: UsageStore
    private var router = ChainRouter()
    public var chains: [Chain] { router.chains }

    /// The shape of workspaces.json.
    private struct Snapshot: Codable {
        var workspaces: [Workspace]
        var agents: [AgentRecord]
        var layout: PaneLayout?
        var panel: SidePanel?
        var lastPanel: SidePanel?
        var chains: [Chain]?
        var folderOrder: FolderOrder?
    }

    /// Where the latest edit made to workspaces.json from outside was kept, until the user dismisses it.
    public private(set) var outsideEdit: URL?
    /// What workspaces.json held when it was last read or written.
    @ObservationIgnored private var lastSaved: Data?

    @ObservationIgnored let root: URL
    @ObservationIgnored private let makeHarness: @Sendable (HarnessKind) -> any Harness
    @ObservationIgnored private let ledger: ProcessLedger
    /// What terminal panes run.
    @ObservationIgnored public let shells: Shells
    /// Told when an agent finishes, fails or asks for approval, whether or not anyone is looking.
    @ObservationIgnored public var onAlert: (@MainActor (AgentAlert) -> Void)?
    /// Does something in an agent's browser, which the app keeps, and returns what to tell the agent.
    @ObservationIgnored public var browse: (@MainActor (AgentID, BrowserAction) async throws(BridgeError) -> String)?
    @ObservationIgnored public var onRemove: (@MainActor (AgentID) -> Void)?
    /// Told when an agent's terminal closes, to end its shell.
    @ObservationIgnored public var onCloseTerminal: (@MainActor (AgentID) -> Void)?
    /// The model the user wants new agents of a harness to start on, for agents that other agents create.
    @ObservationIgnored public var preferredModel: (@MainActor (HarnessKind) -> String?)?
    /// What agents do when a usage limit stops them.
    @ObservationIgnored public var failoverPolicy: (@MainActor () -> FailoverPolicy)?
    /// How the usage report words the account's limits.
    @ObservationIgnored public var limitDisplay: (@MainActor () -> LimitDisplay)?
    /// How many times in a row agents may pass work to each other without the user; nil is no limit.
    @ObservationIgnored public var passLimit: (@MainActor () -> Int?)?
    /// Whether agents may name their own conversations; they may when this is nil.
    @ObservationIgnored public var letsAgentsRename: (@MainActor () -> Bool)?
    /// Whether a worker's chat leaves the sidebar, and its pane closes, once it has finished; they do when this is nil.
    @ObservationIgnored public var hidesFinishedWorkers: (@MainActor () -> Bool)?
    /// How long after a worker's turn its pane closes.
    @ObservationIgnored var finishedPaneDelay: Duration = .seconds(2)
    /// The size, in tokens, from which agents are asked to have their conversations compacted; nil turns
    /// that off. `SmartCompact.defaultLimit` when this isn't set.
    @ObservationIgnored public var compactAfter: (@MainActor () -> Int?)?
    var compactionLimit: Int? { if let compactAfter { compactAfter() } else { SmartCompact.defaultLimit } }
    @ObservationIgnored var modelOptions: @MainActor (HarnessKind) async -> [ModelOption] = {
        await ModelCatalog.shared.loadedOptions(for: $0)
    }
    @ObservationIgnored var cliSessions = CLISessions.live
    @ObservationIgnored var bridge: (server: BridgeServer, shim: URL)?

    public nonisolated static var defaultRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Parabolic", directoryHint: .isDirectory)
    }

    private var snapshotURL: URL { root.appending(path: "workspaces.json") }
    private var sessionsDir: URL { root.appending(path: "sessions", directoryHint: .isDirectory) }

    public init(root: URL = AgentStore.defaultRoot,
                makeHarness: @escaping @Sendable (HarnessKind) -> any Harness = AgentStore.liveHarness) {
        self.root = root
        self.makeHarness = makeHarness
        ledger = ProcessLedger(file: root.appending(path: "pids"))
        shells = Shells(ledger: ledger)
        usage = UsageStore(file: root.appending(path: "usage.json"))
        try? FileManager.default.createDirectory(at: root.appending(path: "sessions"), withIntermediateDirectories: true)
        ledger.reapOrphans()

        let saved = try? Data(contentsOf: snapshotURL)
        lastSaved = saved
        let snapshot = saved.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        // The next save would write over a file that a hand edit broke.
        if let saved, snapshot == nil { try? saved.write(to: root.appending(path: "workspaces.unreadable.json")) }
        workspaces = snapshot?.workspaces ?? []
        sessions = (snapshot?.agents ?? []).compactMap { record in
            var record = record
            record.settleNameSource()
            return workspaces.first { $0.id == record.workspaceID }.map { makeSession(record, folder: $0.folder) }
        }
        layout = snapshot?.layout ?? PaneLayout()
        layout.keepAgents { id in sessions.contains { $0.id == id } }
        keepParents { id in sessions.contains { $0.id == id } }
        router = ChainRouter(snapshot?.chains ?? [])
        router.keepAgents { id in sessions.contains { $0.id == id } }
        // Only now that the rest is loaded, because setting these saves.
        panel = snapshot?.panel
        lastPanel = snapshot?.lastPanel ?? panel ?? .changes
        folderOrder = snapshot?.folderOrder ?? .oldestFirst
        // The restored focus is on screen. A turn that quitting cut short is marked only in memory until saved.
        if let focused = layout.focusedAgent { session(focused)?.hasUnseenResult = false }
        if sessions.contains(where: \.hasUnseenResult) { save() }
    }

    /// Every Codex agent is a thread on this one process.
    nonisolated static let codexServer = CodexAppServer(ledger: ProcessLedger(file: defaultRoot.appending(path: "pids")))

    /// Keeps `usage` current from launch on.
    public func followUsage() {
        followUsage(codex: Self.codexServer) {
            try await ClaudeLimits.load(ledger: ProcessLedger(file: Self.defaultRoot.appending(path: "pids")))
        }
    }

    func followUsage(codex server: CodexAppServer, pollingEvery interval: Duration = .seconds(30),
                     claude claudeLimits: @escaping @Sendable () async throws -> [RateLimitWindow] = { [] }) {
        // Claude's otherwise come only with an agent's turns.
        Task { [usage] in
            let asked = Date.now
            guard let windows = try? await claudeLimits(), !windows.isEmpty,
                  usage.readings[.claude].map({ $0.readAt < asked }) ?? true else { return }
            usage.record(windows, from: .claude)
        }
        // Codex reports limits for the whole server rather than in any agent's thread.
        Task { [usage] in
            await server.launch()
            for await windows in server.rateLimits { usage.record(windows, from: .codex) }
        }
        // One long turn can spend a whole limit, so its end is too late to hear of it. The limits are
        // the account's, so one working agent asks for all of its harness's.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self else { return }
                for kind in HarnessKind.allCases {
                    let working = sessions.first { $0.record.harness == kind && $0.status.isMidTurn && !$0.isBetweenHarnesses }
                    // Not awaited: a harness that never answers must not hold up the other's.
                    Task { await working?.refreshLimits() }
                }
            }
        }
    }

    public nonisolated static func liveHarness(_ kind: HarnessKind) -> any Harness {
        switch kind {
        case .claude: ClaudeHarness(ledger: ProcessLedger(file: defaultRoot.appending(path: "pids")))
        case .codex: CodexHarness(server: codexServer)
        }
    }

    /// The main (not overflow) model ids, default first.
    public static func models(for kind: HarnessKind) -> [String] {
        ModelCatalog.shared.options(for: kind).filter { !$0.isOverflow }.map(\.id)
    }

    /// The agents that work in the folder, wherever the sidebar lists them.
    public func agents(in workspace: Workspace) -> [AgentSession] {
        sessions.filter { $0.record.workspaceID == workspace.id }
    }

    /// An agent waiting for a usage limit to reset still has work to do. One waiting for the user's
    /// approval, answer or Continue doesn't until they reply.
    public var hasWorkingAgent: Bool {
        sessions.contains { session in
            session.status == .working || session.status == .waitingForReset && !session.canContinue
                || session.transcript.hasWorkingSubagent
        }
    }

    public func session(_ id: AgentID) -> AgentSession? { sessions.first { $0.id == id } }

    /// The listed agent next to the focused one in the sidebar's order, wrapping round. nil when there
    /// is no other to go to.
    public func agent(_ step: AgentStep) -> AgentID? {
        let all = allGroups.flatMap(\.agents)
        let listed = Set(sidebarGroups(matching: sidebarFilter).flatMap(\.agents).map(\.id))
        let ordered = step == .next ? all : all.reversed()
        let focused = panelAgent?.id
        let start = ordered.firstIndex { $0.id == focused }.map { $0 + 1 } ?? 0
        return (ordered[start...] + ordered[..<start]).first { $0.id != focused && listed.contains($0.id) }?.id
    }

    public func showAgent(_ step: AgentStep) {
        if let id = agent(step) { arrange { $0.show(id) } }
    }

    /// Changes the panes. Focusing an agent's pane marks its result seen.
    public func arrange(_ change: (inout PaneLayout) -> Void) {
        var updated = layout
        change(&updated)
        guard updated != layout else { return }
        drafts.follow(layout.panes, to: updated.panes)
        layout = updated
        if !isTreeOpen, let focused = layout.focusedAgent { session(focused)?.hasUnseenResult = false }
        save()
    }

    /// From now on, each turn `source` finishes is sent to `target`.
    public func chain(_ source: AgentID, to target: AgentID) { rewire { $0.connect(source, to: target) } }
    public func unchain(_ source: AgentID, from target: AgentID) { rewire { $0.disconnect(source, from: target) } }

    /// The chain between two agents, of which there is at most one each way.
    func chain(from source: AgentID, to target: AgentID) -> Chain? { router.chain(from: source, to: target) }

    /// Sets a start, creating its agent if it names a new one. It replaces the start being edited, and
    /// any chain between the two.
    public func setStart(_ draft: StartDraft) {
        guard draft.isComplete, session(draft.source) != nil else { return }
        let target: AgentID
        switch draft.target {
        case .agent(let id):
            guard id != draft.source, session(id) != nil else { return }
            target = id
        case .new(let harness, let model, let folder, let mode):
            target = createAgent(harness: harness, model: model, folder: folder, permissionMode: mode).id
        }
        rewire {
            // Only that very start: once it has run, the two may have another chain.
            if let old = draft.editing, $0.chains.contains(old) { $0.disconnect(old.source, from: old.target) }
            $0.connect(Chain(source: draft.source, target: target, prompt: draft.trimmedPrompt,
                             includesFinalMessage: draft.includesFinalMessage))
        }
    }

    /// Runs a start without waiting for the source, on the last thing it said. The user's doing, so it
    /// is no pass between agents.
    public func startNow(_ start: Chain) {
        guard !start.repeats, chains.contains(start), let source = session(start.source), let target = session(start.target) else { return }
        let lastReply = source.transcript.items.lazy.reversed().compactMap {
            if case .assistant(_, let text, false) = $0, !text.allSatisfy(\.isWhitespace) { text } else { nil }
        }.first
        send(AgentMessage(text: start.render(source: source.record.name, finalText: lastReply), hops: 0), to: target, along: start)
    }

    private func send(_ message: AgentMessage, to target: AgentSession, along chain: Chain) {
        // Not through `rewire`, which saves: `deliver` saves the message and the start's end together,
        // so quitting can't come between them and lose the start or run it twice.
        if !chain.repeats { router.disconnect(chain.source, from: chain.target) }
        deliver(message, to: target, from: chain.source)
    }

    /// The circle a chain is part of, if it is; its other links can be messages agents send by themselves.
    public func loop(through chain: Chain) -> ChainLoop? {
        let messages = sessions.flatMap { session in session.senders.map { (from: $0, to: session.id) } }
        let agents = router.circle(through: chain, messages: messages)
        guard let latest = sessions.filter({ agents.contains($0.id) }).max(by: { $0.turnStart < $1.turnStart }) else { return nil }
        return ChainLoop(agents: agents, passes: latest.hops)
    }

    /// Removes the chains inside the loop and stops the turns it started.
    public func stop(_ loop: ChainLoop) {
        // First, so nothing that ends now is passed on.
        rewire { router in
            for chain in router.chains where chain.repeats && loop.agents.contains(chain.source) && loop.agents.contains(chain.target) {
                router.disconnect(chain.source, from: chain.target)
            }
        }
        for session in sessions where loop.agents.contains(session.id) { session.stopWork(from: loop.agents) }
    }

    /// Whether `agent` may pass its work on to `target`; says so in its transcript if not.
    func mayPass(from agent: AgentSession, to target: AgentSession) -> Bool {
        guard let limit = passLimit?(), agent.hops >= limit else { return true }
        agent.note("Not sent on to \(target.record.name): agents have passed this on \(limit) \(limit == 1 ? "time" : "times"), the limit in "
                   + "Settings > Agents. Your next message starts the count again.")
        return false
    }

    private func rewire(_ change: (inout ChainRouter) -> Void) {
        var updated = router
        change(&updated)
        guard updated != router else { return }
        router = updated
        save()
    }

    /// Starts the turns of agents whose messages, limits or next steps were still waiting when Parabolic last quit.
    public func releaseInboxes() {
        sessions.forEach { $0.continueWaiting() }
        for session in sessions where session.record.inbox != nil || session.record.compaction != nil { session.releaseWaiting() }
    }

    private func sendOn(_ turn: TurnSummary, of source: AgentSession) {
        // Also after a compaction, which can be the last thing a worker does.
        closePaneOnceDone(source.id)
        if !turn.interrupted { usage.unblock(source.record.harness) }
        // The agent isn't done yet, or was before this.
        guard turn.role == nil else { return }
        for route in router.routes(for: turn, of: source.id, named: source.record.name, hops: source.hops) {
            guard let target = session(route.chain.target), mayPass(from: source, to: target) else { continue }
            send(route.message, to: target, along: route.chain)
        }
    }

    /// Adds the folder as a workspace, or returns the existing one for that folder. Unless it's `forWorkers`,
    /// the folder is the user's from then on.
    @discardableResult
    public func addWorkspace(folder: URL, forWorkers: Bool = false) -> Workspace {
        let folder = folder.standardizedFileURL
        if let index = workspaces.firstIndex(where: { $0.folder.standardizedFileURL.path == folder.path }) {
            if !forWorkers, workspaces[index].isForWorkers == true {
                workspaces[index].isForWorkers = nil
                save()
            }
            return workspaces[index]
        }
        var workspace = Workspace(folder: folder)
        if forWorkers { workspace.isForWorkers = true }
        workspaces.append(workspace)
        save()
        return workspace
    }

    /// `nameSource` is who chose `name`. `replaying` seeds the agent's history, as if it had already run those events.
    /// The agent is a worker of `starter`, if that one is still there.
    @discardableResult
    public func createAgent(harness: HarnessKind, model: String, folder: URL, name: String? = nil, nameSource: NameSource = .user,
                            permissionMode: PermissionMode = .default, startedBy starter: AgentID? = nil,
                            replaying events: [AgentEvent] = []) -> AgentSession {
        let parent = starter.flatMap(session)?.id
        let workspace = addWorkspace(folder: folder, forWorkers: parent != nil)
        var record = AgentRecord(name: name ?? nextName(for: harness), nameSource: name == nil ? .automatic : nameSource,
                                 harness: harness, model: model, workspaceID: workspace.id)
        if let parent {
            record.parent = parent
            record.isWorker = true
        }
        // Another agent's mode can be one this harness doesn't have.
        if permissionMode != .default, harness.permissionModes.contains(permissionMode) { record.permissionMode = permissionMode }
        let log = EventLog(url: sessionsDir.appending(path: "\(record.id).jsonl"))
        log.append(contentsOf: events)
        let session = makeSession(record, folder: workspace.folder)
        sessions.append(session)
        save()
        return session
    }

    /// A new agent in the same folder, harness, model and modes, whose conversation goes on from a
    /// copy of this one's. nil mid-turn, when there is no settled history to copy.
    public func fork(_ id: AgentID) -> AgentSession? {
        guard let source = session(id), !source.status.isMidTurn else { return nil }
        let forked = createAgent(harness: source.record.harness, model: source.record.model, folder: source.folder,
                                 name: "\(source.record.name) (fork)",
                                 nameSource: source.record.nameSource == .user ? .user : .automatic,
                                 permissionMode: source.permissionMode,
                                 // The source's subagents aren't the copy's.
                                 replaying: source.log.read(folder: source.folder.path)
                                    .filter { if case .subagent = $0 { false } else { true } })
        forked.record.effort = source.record.effort
        forked.record.fastMode = source.record.fastMode
        // A source that hasn't yet started its own branch would have gone on from that branch.
        forked.record.branch = source.record.branch ?? source.record.sessionID.map { SessionBranch(from: SessionRef(id: $0)) }
        save()
        return forked
    }

    public func removeAgent(_ id: AgentID) {
        guard let session = session(id) else { return }
        removeAgents([session])
    }

    /// Removes the folder with every agent the sidebar lists under it, wherever those work.
    public func removeWorkspace(_ workspace: Workspace) {
        guard workspaces.contains(where: { $0.id == workspace.id }) else { return }
        let homes = homes
        removeAgents(sessions.filter { homes[$0.id] == workspace.id }, and: workspace)
    }

    private func removeAgents(_ asked: [AgentSession], and workspace: Workspace? = nil) {
        // First, because what is hidden depends on everything below.
        let removed = asked + hiddenWorkers(under: asked)
        let ids = Set(removed.map(\.id))
        sessions.removeAll { ids.contains($0.id) }
        layout.keepAgents { !ids.contains($0) }
        router.keepAgents { !ids.contains($0) }
        keepParents { !ids.contains($0) }
        // An agent listed under another folder can still work in this one, and is lost on relaunch without it.
        let used = Set(sessions.map(\.record.workspaceID))
        workspaces.removeAll { ($0.id == workspace?.id || $0.isForWorkers == true) && !used.contains($0.id) }
        for session in removed { drafts.discard(agent: session.id) }
        save()
        for session in removed {
            onRemove?(session.id)
            Task {
                await session.disconnect()
                // Only once disconnected: until then an event in flight could write the log back.
                try? FileManager.default.removeItem(at: session.log.url)
            }
        }
    }

    /// Stops every harness process and shell. Call from applicationWillTerminate.
    public func shutdown() {
        bridge?.server.stop()
        shells.endAll()
        // The app may exit before any async stop runs, so signal the process groups synchronously.
        ledger.terminateAll()
        for session in sessions {
            Task { await session.disconnect() }
        }
    }

    private func makeSession(_ record: AgentRecord, folder: URL) -> AgentSession {
        AgentSession(record: record, folder: folder,
                     log: EventLog(url: sessionsDir.appending(path: "\(record.id).jsonl")),
                     makeHarness: makeHarness,
                     recordChanged: { [weak self] in self?.save() },
                     isFocused: { [weak self] in self?.isTreeOpen == false && self?.layout.focusedAgent == $0 },
                     alert: { [weak self] in self?.onAlert?($0) },
                     bridge: { [weak self] in self?.bridgeAccess(for: $0) },
                     turnFinished: { [weak self] in self?.sendOn($1, of: $0) },
                     pulse: { [weak self] in self?.pulse(from: $0, to: $1) },
                     limitsReported: { [usage] in usage.record($1, from: $0) },
                     limits: { [usage] in usage.readings[$0] },
                     limitDisplay: { [weak self] in self?.limitDisplay?() ?? .used },
                     failover: FailoverContext(
                        exhausted: { [usage] in usage.limitReached($0, resetsAt: $1) },
                        unavailable: { [usage] in usage.block($0, until: .now + Failover.retryInterval) },
                        step: { [weak self] in self?.failoverStep(for: $0) ?? .stop },
                        defaultModel: { [weak self] in await self?.modelToTakeOver(on: $0) }),
                     compactionLimit: { [weak self] in self?.compactionLimit })
    }

    private func failoverStep(for agent: AgentRecord) -> Failover.Step {
        Failover.step(failoverPolicy?() ?? .off, on: agent.harness, hasMoved: agent.hasSwitched == true) { usage.blockedUntil($0) }
    }

    private func modelToTakeOver(on harness: HarnessKind) async -> String? {
        let options = await modelOptions(harness)
        guard let fallback = options.first(where: \.isDefault) ?? options.first else { return nil }
        return preferredModel?(harness) ?? fallback.id
    }

    /// "Claude 3" when Claude 1 and 2 exist. Never reuses a number still on screen, or one an agent had
    /// earlier in its conversation, since messages for that agent may still use it.
    private func nextName(for kind: HarnessKind) -> String {
        let taken = sessions.flatMap { [$0.record.name] + ($0.record.earlierNames ?? []) }.compactMap(kind.number(inAutomaticName:))
        return kind.automaticName((taken.max() ?? 0) + 1)
    }

    private func save() {
        let snapshot = Snapshot(workspaces: workspaces, agents: sessions.map(\.record), layout: layout,
                                panel: panel, lastPanel: lastPanel, chains: chains, folderOrder: folderOrder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(snapshot) else { return }
        // Someone else's edit is kept beside ours rather than lost under it; if it can't be, nothing is written.
        if let found = try? Data(contentsOf: snapshotURL), found != lastSaved, found != data {
            guard let copy = keepAside(found) else { return }
            outsideEdit = copy
        }
        if (try? data.write(to: snapshotURL, options: .atomic)) != nil { lastSaved = data }
    }

    /// Writes to the first of `workspaces.outside.json`, `workspaces.outside-2.json`, … still free.
    private func keepAside(_ data: Data) -> URL? {
        var number = 1
        var url = root.appending(path: "workspaces.outside.json")
        while FileManager.default.fileExists(atPath: url.path) {
            number += 1
            url = root.appending(path: "workspaces.outside-\(number).json")
        }
        return (try? data.write(to: url, options: .withoutOverwriting)) != nil ? url : nil
    }

    public func dismissOutsideEdit() { outsideEdit = nil }
}

extension HarnessKind {
    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }
}
