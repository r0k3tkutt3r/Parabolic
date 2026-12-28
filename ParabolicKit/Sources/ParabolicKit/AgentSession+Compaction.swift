import Foundation

/// The compaction a session last started, until the next turn's first response.
struct CompactionRun {
    var shown: Compaction
    /// What the harness said of it. The next turn end is then its own.
    var result: CompactionResult?
    /// What went wrong in the turn before, in case the harness dies of it.
    var failure: String?
    var isRunning: Bool { shown.outcome == .running }
}

extension AgentSession {
    var isCompacting: Bool { compactionRun?.isRunning == true }

    // MARK: Marking

    /// Takes the agent's word that this is a good point to compact at, and returns what to tell it.
    func mark(_ notes: CompactionNotes) -> String {
        guard let limit = compactionLimit() else { return SmartCompact.turnedOff }
        if case .due = record.compaction { return SmartCompact.alreadyDue }
        // The call can come late: after its turn, or after Stop.
        guard [.working, .awaitingApproval].contains(transcript.turnStatus), !isStopping else { return SmartCompact.turnOver }
        guard let usage = transcript.contextUsage, SmartCompact.isFull(usage, limit: limit) else {
            return SmartCompact.notYet(usedTokens: transcript.contextUsage?.usedTokens)
        }
        record.compaction = .marked(notes)
        recordChanged()
        return SmartCompact.accepted(usedTokens: usage.usedTokens, notes)
    }

    func dropMark() {
        guard record.compaction != nil else { return }
        record.compaction = nil
        recordChanged()
    }

    /// Tells the agent its conversation is getting long, once a turn, until it marks a stopping point.
    /// Only while a call of its own runs: the model is then called again, and reads this in the same turn.
    func remindToCompact() {
        guard !hasReminded, status == .working, held == nil, record.compaction == nil, isOfferedMark,
              let usage = transcript.contextUsage, SmartCompact.isFull(usage, limit: compactionLimit()),
              transcript.isRunningOwnCall else { return }
        hasReminded = true
        tellAgent(SmartCompact.reminder(usedTokens: usage.usedTokens)) { [weak self] in self?.hasReminded = false }
    }

    /// What the context meter says of it; nil while it's off or already under way.
    public var compactionPlan: String? {
        guard let limit = compactionLimit() else { return nil }
        switch record.compaction {
        case .marked: return "Compacts when this turn ends"
        case .due: return nil
        case nil:
            let usage = transcript.contextUsage
            return SmartCompact.isFull(usage, limit: limit) ? "Compacts at the agent's next stopping point"
                : "Compacts at a stopping point after \(SmartCompact.tokens(SmartCompact.threshold(limit, windowTokens: usage?.windowTokens))) tokens"
        }
    }

    // MARK: The turn's end

    /// Decides what a marked turn's end leads to, before anyone hears of it. Returns the end to report,
    /// and whether to keep it quiet because the work goes on.
    func settleMark(_ event: AgentEvent) -> (event: AgentEvent, isQuiet: Bool) {
        if case .due(let notes, _, _, _) = record.compaction, notes.next != nil {
            // Before the compaction could start, Claude ran a turn by itself, or the harness died.
            switch event {
            case .turnCompleted(let turn): return (.turnCompleted(turn.with(role: .pause)), true)
            case .turnFailed: return (event, true)
            case .limitReached:
                // For the brief, which knows the next step from here.
                ingest(.compaction(compaction(of: notes, .skipped)))
            default: break
            }
        }
        guard case .marked(let notes) = record.compaction else { return (event, false) }
        let end: SmartCompact.TurnEnd
        switch event {
        case .turnCompleted(let turn): end = turn.interrupted ? .cutOff : transcript.hasPendingPlan ? .planWaiting : .finished
        case .turnFailed, .limitReached: end = .cutOff
        default: return (event, false)
        }
        let step = SmartCompact.step(after: end, notes, isFull: SmartCompact.isFull(transcript.contextUsage, limit: compactionLimit()))
        guard step != .dropMark, case .turnCompleted(let turn) = event else {
            dropMark()
            return (event, false)
        }
        // From here on what the user types waits.
        let typed = held ?? []
        held = typed
        record.compaction = .due(notes, hops: hops, senders: senders, unsent: typed)
        recordChanged()
        compactionRun = step == .goOn ? CompactionRun(shown: compaction(of: notes, .skipped)) : nil
        return notes.next == nil ? (event, false) : (.turnCompleted(turn.with(role: .pause)), true)
    }

    private func compaction(of notes: CompactionNotes, _ outcome: Compaction.Outcome) -> Compaction {
        Compaction(id: UUID().uuidString, notes: notes, before: transcript.contextUsage?.usedTokens ?? 0, outcome: outcome)
    }

    /// Between turns, takes a due compaction one step further. Returns whether there is one, which
    /// everything that waits for the agent then waits for too.
    func advanceCompaction() -> Bool {
        guard case .due(let notes, let hops, let senders, _) = record.compaction else { return false }
        switch compactionRun?.shown.outcome {
        case nil: startCompaction(notes, hops: hops, senders: senders)
        case .running: break
        case .done: goOn(notes, hops: hops, senders: senders, because: .compacted)
        case .failed, .stopped, .skipped: goOn(notes, hops: hops, senders: senders, because: .unchanged)
        }
        return true
    }

    private func startCompaction(_ notes: CompactionNotes, hops: Int, senders: Set<AgentID>) {
        let run = CompactionRun(shown: compaction(of: notes, .running))
        compactionRun = run
        ingest(.compaction(run.shown))
        let typed = held ?? []
        runTurn(canSteer: false, hops: hops, senders: senders, continuing: true) { try await $0.perform(.compact(notes: notes.keep)) }
        held = typed
    }

    /// Sends the next step, along with what waited for it.
    private func goOn(_ notes: CompactionNotes, hops: Int, senders: Set<AgentID>, because reason: SmartCompact.Reason) {
        if case .skipped = compactionRun?.shown.outcome, let run = compactionRun { ingest(.compaction(run.shown)) }
        dropMark()
        guard let next = notes.next else { return releaseWaiting() }
        let typed = held ?? [], inbox = takeInbox()
        let order = SmartCompact.goOn(next, because: reason)
        ingest(.toldAgent(order))
        let input = UserInput(joining: [UserInput(text: order)] + typed + inbox.map { UserInput(text: $0.text) })
        // A turn the user had a part in starts the count again.
        runTurn(hops: typed.isEmpty ? ([hops] + inbox.map(\.hops)).max()! : 0,
                senders: senders.union(inbox.compactMap(\.sender)), continuing: true) { try await $0.send(input) }
    }

    // MARK: While it runs

    /// Follows the compaction under way. Returns whether the event was only the compaction's business.
    func followCompaction(_ event: AgentEvent) -> Bool {
        if case .contextUsage(let usage) = event { noteSize(usage.usedTokens) }
        guard let run = compactionRun, run.isRunning else {
            if event.isResponse { compactionRun = nil }
            return false
        }
        switch event {
        case .compactionEnded(let result):
            compactionRun?.result = result
        // What the CLI says of its own compaction, which the row has.
        case .assistantMessage where run.result != nil: break
        case .turnCompleted(let turn):
            if let result = run.result {
                endCompaction(result, turn)
            } else {
                endOtherTurn(event, turn)
            }
        case .turnFailed(let reason), .limitReached(let reason, _):
            if let result = run.result {
                endCompaction(result)
            } else {
                compactionRun?.failure = reason
            }
        case .status(.idle):
            // Another turn's: the compaction is still to come.
            guard let reason = run.failure else { break }
            compactionRun?.failure = nil
            ingest(.turnFailed(reason), quietly: true)
        case .status(.error): compactionDied()
        default: return false
        }
        return true
    }

    /// Claude starts a turn by itself when a background subagent reports back, and one can come before
    /// the compaction.
    private func endOtherTurn(_ event: AgentEvent, _ turn: TurnSummary) {
        let isPause = compactionRun?.shown.notes.next != nil
        ingest(isPause ? .turnCompleted(turn.with(role: .pause)) : event, quietly: true)
        report(isPause ? turn.with(role: .pause) : turn)
    }

    /// The last reading before the next turn's first response is the new size: one the ended turn asked
    /// for can come after the compaction has started.
    private func noteSize(_ tokens: Int) {
        guard var run = compactionRun, run.isRunning || run.shown.outcome == .done, run.shown.after != tokens else { return }
        run.shown.after = tokens
        compactionRun = run
        ingest(.compaction(run.shown))
    }

    /// Records how the compaction went, and its turn's end. Returns whether a limit that stopped it
    /// leaves the task to go on by itself.
    @discardableResult
    func endCompaction(_ result: CompactionResult, _ turn: TurnSummary? = nil) -> Bool {
        guard var run = compactionRun, run.isRunning else { return false }
        // Stop drops the mark, and nothing else does while this runs.
        let wasStopped = record.compaction == nil
        run.shown.outcome = switch result {
        case .done: .done
        case _ where wasStopped: .stopped
        case .failed(let reason), .limitReached(let reason, _): .failed(reason)
        }
        if run.shown.outcome != .done { run.shown.after = nil }
        compactionRun = run
        ingest(.compaction(run.shown))
        let hasNext = run.shown.notes.next != nil
        let end = TurnSummary(finalText: "", inputTokens: turn?.inputTokens, outputTokens: turn?.outputTokens, costUSD: turn?.costUSD,
                              durationMs: turn?.durationMs, interrupted: wasStopped && hasNext,
                              // Without one, rewinding to the next message would lose the conversation.
                              checkpoint: turn?.checkpoint ?? transcript.lastCheckpoint, role: .compaction)
        ingest(.turnCompleted(end), quietly: true)
        endAwaitedTurn()
        if case .done = result { report(end) }
        guard case .limitReached(let reason, let reset) = result else { return false }
        guard hasNext, !wasStopped else {
            context.exhausted(record.harness, reset)
            return false
        }
        // If the task stops here after all, that is news.
        awaitTurnEnd()
        return stoppedOnLimit(reason, resetsAt: reset)
    }

    /// The harness went away during it.
    func compactionDied(_ reason: String? = nil) {
        guard let run = compactionRun, run.isRunning else { return }
        let result = run.result ?? .failed(reason ?? run.failure ?? "\(record.harness.displayName) stopped while compacting.")
        if !endCompaction(result) { ingest(.status(.idle)) }
    }

    /// Saves what the user typed while it waits, so quitting doesn't lose it.
    func keepUnsent(_ input: UserInput) {
        guard case .due(let notes, let hops, let senders, let unsent) = record.compaction else { return }
        record.compaction = .due(notes, hops: hops, senders: senders, unsent: unsent + [input])
        recordChanged()
    }

    /// Gives up the next step at the user's word. The pause before it is then where the work ended.
    func dropNextStep() {
        if case .due(let notes, _, _, _) = record.compaction, notes.next != nil, !isCompacting {
            ingest(.turnCompleted(TurnSummary(finalText: "", interrupted: true, checkpoint: transcript.lastCheckpoint, role: .compaction)),
                   quietly: true)
        }
        dropMark()
    }

    /// For a compaction whose end no one will hear: Parabolic quit, or the conversation was left.
    /// Returns it as it now stands.
    @discardableResult
    func abandonCompaction() -> Compaction? {
        guard var shown = compactionRun?.shown ?? transcript.runningCompaction, shown.outcome == .running else { return nil }
        shown.outcome = .stopped
        shown.after = nil
        ingest(.compaction(shown))
        ingest(.turnCompleted(TurnSummary(finalText: "", checkpoint: transcript.lastCheckpoint, role: .compaction)), quietly: true)
        ingest(.status(.idle))
        return shown
    }

    /// Picks up what quitting cut short. What waited goes out without compacting again.
    func restoreCompaction() {
        let abandoned = abandonCompaction()
        if case .due(let notes, _, _, let unsent) = record.compaction, notes.next != nil || !unsent.isEmpty {
            compactionRun = CompactionRun(shown: abandoned ?? compaction(of: notes, .skipped))
            held = unsent
        } else {
            record.compaction = nil
        }
    }
}

extension AgentEvent {
    var endsTurn: Bool {
        switch self {
        case .turnCompleted, .turnFailed, .limitReached: true
        default: false
        }
    }

    /// The model has answered.
    fileprivate var isResponse: Bool {
        switch self {
        case .assistantDelta, .assistantMessage, .reasoningDelta, .reasoningMessage, .toolStarted: true
        default: false
        }
    }
}

extension Transcript {
    /// The turn under way proposed a plan that waits for the user. One from before is one they passed over.
    fileprivate var hasPendingPlan: Bool {
        for item in items.reversed() {
            switch item {
            case .turnEnd, .failure: return false
            case .plan(let card) where card.state == .pending: return true
            default: continue
            }
        }
        return false
    }

    fileprivate var lastCheckpoint: String? {
        items.lazy.reversed().compactMap { if case .turnEnd(_, let summary) = $0 { summary } else { nil } }.first?.checkpoint
    }

    fileprivate var runningCompaction: Compaction? {
        items.lazy.reversed().compactMap { item -> Compaction? in
            if case .compaction(let compaction) = item, compaction.outcome == .running { compaction } else { nil }
        }.first
    }

    /// A call the agent itself made in this turn is still going, other than its mark.
    fileprivate var isRunningOwnCall: Bool {
        for item in items.reversed() {
            switch item {
            case .turnEnd, .failure: return false
            case .tool(let card) where card.isRunning && card.call.parentID == nil && ![.compact, .review].contains(card.call.kind): return true
            default: continue
            }
        }
        return false
    }
}
