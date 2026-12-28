import Foundation

/// What a session needs to know, from outside its own conversation, to go on past a usage limit.
struct FailoverContext {
    /// Notes that the harness is out of usage, and until when if it said.
    let exhausted: @MainActor (HarnessKind, Date?) -> Void
    /// Keeps a harness that can't start out of the running for a while.
    let unavailable: @MainActor (HarnessKind) -> Void
    let step: @MainActor (AgentRecord) -> Failover.Step
    /// nil when the harness lists no models, so it isn't there to run.
    let defaultModel: @MainActor (HarnessKind) async -> String?
}

extension AgentSession {
    /// The task is between harnesses, or waiting for one to have room: no harness is running it.
    var isBetweenHarnesses: Bool { failover != nil || status == .waitingForReset }

    /// A usage limit stopped the turn. Returns whether the task goes on by itself.
    @discardableResult
    func stoppedOnLimit(_ message: String, resetsAt reset: Date? = nil) -> Bool {
        if isCompacting { return endCompaction(.limitReached(message, resetsAt: reset)) }
        context.exhausted(record.harness, reset)
        // Marked in the turn the limit cut off.
        if case .marked = record.compaction { dropMark() }
        guard context.step(record) != .stop else {
            dropMark()
            ingest(.limitReached(message, resetsAt: reset))
            return false
        }
        // The task isn't over, so there's nothing to alert the user of.
        ingest(.limitReached(message, resetsAt: reset), notify: false)
        dropConnection()
        // From here on the user's messages wait for whoever goes on.
        if held == nil { held = [] }
        goOn()
        return true
    }

    /// The limit that stopped another agent's turn has reset, and the user decides whether it goes on.
    public var canContinue: Bool { record.wait?.isReady == true }

    /// Goes on with a turn another agent started, which from here on is the user's.
    public func continueTurn() {
        guard canContinue else { return }
        joinWait()
        // With the setting now off, the user's word still counts.
        if context.step(record) == .stop { resume() } else { goOn() }
    }

    /// Makes the waiting turn the user's, so it goes on by itself.
    func joinWait() {
        hops = 0
        record.wait?.hops = 0
        record.wait?.isReady = nil
        recordChanged()
    }

    /// Goes on with a wait that quitting cut short.
    func continueWaiting() {
        guard status == .waitingForReset, failover == nil else { return }
        goOn()
    }

    private func goOn() {
        let step = context.step(record)
        if case .run = step, record.wait != nil, hops > 0 { return holdForUser() }
        switch step {
        case .stop:
            giveUp("Continuing past usage limits is off, so this task stopped.")
        case .run(record.harness):
            resume()
        case .run(let other):
            move(to: other)
        case .wait(let until):
            wait(until: until)
        }
    }

    /// What the agent was about to go on with when a limit stopped its compaction.
    private var nextStep: String? { if case .due(let notes, _, _, _) = record.compaction { notes.next } else { nil } }

    private func holdForUser() {
        guard !canContinue else { return }
        record.wait?.isReady = true
        recordChanged()
        ingest(.notice("The usage limit has reset. Another agent started this turn, so it goes on when you choose Continue."))
    }

    private func wait(until reset: Date) {
        if record.wait?.until != reset {
            record.wait = LimitWait(until: reset, unsent: held ?? [], hops: hops, senders: senders)
            recordChanged()
        }
        if status != .waitingForReset {
            let then = hops > 0 ? "Another agent started this turn, so it then waits for you to continue it." : "Then it goes on."
            ingest(.notice("Waiting for a usage limit to reset at \(reset.formatted(date: .abbreviated, time: .shortened)). \(then)"))
            ingest(.status(.waitingForReset))
        }
        failover = Task { [weak self] in
            // In short naps: a limit can clear early, and the setting can change.
            try? await Task.sleep(for: .seconds(min(max(reset.timeIntervalSinceNow, 0), 15)))
            guard !Task.isCancelled, let self else { return }
            failover = nil
            goOn()
        }
    }

    /// The harness still has the conversation, so it only needs telling to go on.
    private func resume() {
        let hasSession = record.sessionID != nil || record.branch != nil
        let typed = held ?? [], nextStep = nextStep
        endWait()
        ingest(.notice("The usage limit has reset, so \(record.harness.displayName) is going on."))
        let start = hasSession ? UserInput(text: nextStep.map { SmartCompact.goOn($0, because: .limitReset) }
                                           ?? "The usage limit that stopped you has reset. Go on with the task from where you were.")
            : Handoff.brief(of: log.read(), from: record.harness)
        // The brief already has what the user typed.
        let inputs = hasSession ? [start] + typed : [start]
        runTurn(continuing: true, UserInput(joining: inputs))
    }

    private func move(to harness: HarnessKind) {
        if status != .working { ingest(.status(.working)) }
        failover = Task { [weak self, context] in
            let model = await context.defaultModel(harness)
            guard !Task.isCancelled, let self else { return }
            failover = nil
            guard let model else {
                context.unavailable(harness)
                ingest(.notice("\(harness.displayName) couldn't take over, because its models didn't load."))
                goOn()
                return
            }
            handOver(to: harness, model: model)
        }
    }

    /// A harness can't resume another's session, so the new one starts from a brief.
    private func handOver(to harness: HarnessKind, model: String) {
        let brief = Handoff.brief(of: log.read(), from: record.harness)
        let handoff = Handoff(from: record.harness, fromModel: record.model, to: harness, toModel: model, message: brief.text)
        move(to: harness, model: model)
        record.sessionID = nil
        record.branch = nil
        record.hasSwitched = true
        endWait()
        ingest(.handedOff(handoff))
        runTurn(continuing: true, brief)
    }

    /// Puts the agent on another harness, with what it can take of the agent's settings.
    func move(to harness: HarnessKind, model: String) {
        let mode = permissionMode.closest(in: harness)
        record.harness = harness
        record.model = model
        record.permissionMode = mode == .default ? nil : mode
        record.effort = nil
        record.fastMode = nil
    }

    /// Stops trying, at the user's word.
    func giveUp(_ reason: String) {
        let unsent = held?.isEmpty == false ? " What you typed since wasn't sent." : ""
        dropNextStep()
        endWait()
        ingest(.notice(reason + unsent))
        ingest(.status(.idle))
    }

    func endWait() {
        failover?.cancel()
        failover = nil
        held = nil
        record.wait = nil
        record.compaction = nil
        recordChanged()
    }

    private func runTurn(continuing: Bool, _ input: UserInput) {
        runTurn(hops: hops, continuing: continuing) { try await $0.send(input) }
    }
}

#if DEBUG
extension AgentStore {
    /// Pretends the harness has run out until `reset`, stopping the turns its agents are in. Real
    /// limits can't be had on demand.
    public func injectLimit(on harness: HarnessKind, until reset: Date) {
        usage.block(harness, until: reset)
        for session in sessions where session.record.harness == harness && session.status.isMidTurn && !session.isBetweenHarnesses {
            session.injectLimit()
        }
    }

    public func clearInjectedLimits() { HarnessKind.allCases.forEach(usage.unblock) }
}

extension AgentSession {
    fileprivate func injectLimit() {
        guard !stoppedOnLimit("\(record.harness.displayName) hit its usage limit (injected from the Debug menu).") else { return }
        // A real limit ends the turn by itself.
        dropConnection()
        ingest(.status(.idle))
        releaseWaiting()
    }
}
#endif
