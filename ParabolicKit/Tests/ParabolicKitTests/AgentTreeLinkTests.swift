import Foundation
import Observation
import Testing
@testable import ParabolicKit

private struct Hop: Equatable {
    let from, to: AgentTreeNode.ID
    init(_ from: AgentTreeNode.ID, _ to: AgentTreeNode.ID) { self.from = from; self.to = to }
}

/// Every pulse a store has shown since this was made. They expire, so a busy machine could miss one by looking late.
@MainActor private final class PulseLog {
    private let store: AgentStore
    private var seen: [AgentTreePulse] = []

    init(_ store: AgentStore) { self.store = store; follow() }

    var hops: [Hop] {
        take()
        return seen.map { Hop($0.from, $0.to) }
    }

    private func take() { seen += store.treePulses.filter { !seen.contains($0) } }

    private func follow() {
        withObservationTracking { take() } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
    }
}

/// A store whose agents echo what they're sent; "long" starts a turn that the next message ends.
@MainActor private final class Team {
    let fakes = FakeHarnesses(FakeBehavior(turn: { text, _ in
        text == "long" ? [.status(.working)] : FakeBehavior.echo(text, "session-\(text)")
    }))
    let root: URL
    let folder: URL
    let store: AgentStore
    let pulses: PulseLog

    init() throws {
        root = try temporaryRoot()
        folder = root.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = AgentStore(root: root, makeHarness: fakes.make)
        store.modelOptions = { _ in [ModelOption(id: "small", displayName: "Small", isDefault: true)] }
        store.cliSessions = CLISessions(list: { _, _ in [] }, read: { _, _, _ in [] })
        pulses = PulseLog(store)
    }

    func agent(mode: PermissionMode = .default) -> AgentSession {
        store.createAgent(harness: .claude, model: "small", folder: folder, permissionMode: mode)
    }

    func message(from sender: AgentSession, to target: AgentSession) async throws {
        _ = try await store.perform(.sendMessage(to: target.id.description, text: "hi"), for: sender.id)
    }

    func spawn(from caller: AgentSession) async throws -> AgentSession {
        _ = try await store.perform(.spawnAgent(harness: .claude, model: nil, effort: "low", folder: nil, prompt: "work"), for: caller.id)
        return try #require(store.sessions.last)
    }

    /// The agent's harness, once it has answered a message and is free.
    func harness(of agent: AgentSession) async throws -> FakeHarness {
        agent.send("hello")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "the turn ends")
        return try #require(fakes.all.last)
    }

    /// Answers the card the agent waits on.
    func answer(_ agent: AgentSession, _ decision: ApprovalDecision) throws {
        let asked = agent.transcript.items.compactMap { if case .approval(let card) = $0 { card.approval.id } else { nil } }
        agent.respond(to: try #require(asked.last), decision)
    }

    func relaunched() -> AgentStore { AgentStore(root: root, makeHarness: fakes.make) }
}

@MainActor private func hop(_ from: AgentSession, _ to: AgentSession) -> Hop { Hop(.agent(from.id), .agent(to.id)) }

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentTreeLinkTests {
    @Test func aWorkerCanStartAWorkerAndTheLinksOutliveARelaunch() async throws {
        let team = try Team()
        let lead = team.agent()
        let worker = try await team.spawn(from: lead)
        let helper = try await team.spawn(from: worker)
        #expect([lead, worker, helper].map(\.record.parent) == [nil, lead.id, worker.id])
        #expect(team.pulses.hops == [hop(lead, worker), hop(worker, helper)])

        let relaunched = team.relaunched()
        #expect(relaunched.sessions.map(\.record.parent) == [nil, lead.id, worker.id])
        #expect(relaunched.treePulses.isEmpty)
    }

    @Test func aSpawnThatIsRefusedLeavesNothing() async throws {
        let team = try Team()
        let lead = team.agent()
        for call in [BridgeCall.spawnAgent(harness: .claude, model: "huge", effort: "low", folder: nil, prompt: "work"),
                     .spawnAgent(harness: .claude, model: nil, effort: "low", folder: "nowhere", prompt: "work")] {
            await #expect(throws: BridgeError.self) { try await team.store.perform(call, for: lead.id) }
        }
        #expect(team.store.sessions.map(\.id) == [lead.id])
        #expect(team.pulses.hops.isEmpty)
    }

    @Test func theFirstToMessageAnAgentIsItsParentWhateverComesAfter() async throws {
        let team = try Team()
        let first = team.agent(), second = team.agent(), third = team.agent()
        try await team.message(from: first, to: second)
        try await team.message(from: second, to: first)
        try await team.message(from: third, to: second)
        #expect([first, second, third].map(\.record.parent) == [nil, first.id, nil], "a reply and a later sender move nothing")
        #expect(team.pulses.hops == [hop(first, second), hop(second, first), hop(third, second)])
    }

    @Test func aBusyAgentsMessagePulsesWhenSentAndNotAgainWhenRead() async throws {
        let team = try Team()
        let first = team.agent(), second = team.agent()
        second.send("long")
        try await team.message(from: first, to: second)
        #expect(second.record.inbox?.count == 1)
        #expect(second.record.parent == first.id)
        #expect(team.pulses.hops == [hop(first, second)])
        second.send("finish")
        await eventually({ second.record.inbox == nil && second.status == .idle }, "it reads the message")
        #expect(team.pulses.hops == [hop(first, second)])
    }

    @Test func aLinkThatWouldCloseACircleIsRefusedButTheMessageStillShows() async throws {
        let team = try Team()
        let a = team.agent(), b = team.agent(), c = team.agent()
        try await team.message(from: a, to: b)
        try await team.message(from: b, to: c)
        try await team.message(from: c, to: a)
        #expect([a, b, c].map(\.record.parent) == [nil, a.id, b.id])
        #expect(team.pulses.hops.last == hop(c, a))
        team.store.link(a.id, to: a.id)
        #expect(a.record.parent == nil)
    }

    @Test func linkingUnderASavedCircleEnds() throws {
        let team = try Team()
        let a = team.agent(), b = team.agent(), c = team.agent()
        a.record.parent = b.id
        b.record.parent = a.id
        team.store.link(c.id, to: a.id)
        #expect(c.record.parent == a.id)
        #expect(team.relaunched().session(c.id)?.record.parent == a.id)
    }

    @Test func anAgentWhoseStarterIsRemovedMeanwhileHasNoParent() async throws {
        let team = try Team()
        let lead = team.agent()
        team.store.modelOptions = { [store = team.store] _ in
            store.removeAgent(lead.id)
            return [ModelOption(id: "small", displayName: "Small", isDefault: true)]
        }
        #expect(try await team.spawn(from: lead).record.parent == nil)
    }

    @Test func chainsAndStartsLinkWhenTheySendAndNotBefore() async throws {
        let team = try Team()
        let source = team.agent(), chained = team.agent(), started = team.agent()
        team.store.chain(source.id, to: chained.id)
        team.store.setStart(StartDraft(source: source.id, target: .agent(started.id), prompt: "go", includesFinalMessage: false))
        #expect(chained.record.parent == nil && started.record.parent == nil)
        source.send("one")
        await eventually({ chained.record.parent == source.id && started.record.parent == source.id }, "both got the turn")
        #expect(team.pulses.hops == [hop(source, chained), hop(source, started)])
    }

    @Test func aMessagePastTheLimitOnPassesMakesNoLinkAndNoPulse() async throws {
        let team = try Team()
        team.store.passLimit = { 0 }
        let source = team.agent(), chained = team.agent(), other = team.agent()
        team.store.chain(source.id, to: chained.id)
        source.send("one")
        await eventually({ source.transcript.items.contains { if case .notice = $0 { true } else { false } } }, "the chain is refused")
        await #expect(throws: BridgeError.self) { try await team.message(from: source, to: other) }
        #expect(chained.record.parent == nil && other.record.parent == nil)
        #expect(team.pulses.hops.isEmpty)
    }

    @Test(arguments: [ApprovalDecision.allowOnce, .deny])
    func aMessageTheUserIsAskedAboutLinksOnlyOnceAllowed(decision: ApprovalDecision) async throws {
        let team = try Team()
        let careful = team.agent(), loose = team.agent(mode: .auto)
        careful.send("long")
        let sending = Task { try? await team.message(from: careful, to: loose) }
        await eventually({ careful.status == .awaitingApproval }, "the user is asked")
        #expect(loose.record.parent == nil && team.pulses.hops.isEmpty)
        try team.answer(careful, decision)
        await sending.value
        let isAllowed = decision == .allowOnce
        #expect(loose.record.parent == (isAllowed ? careful.id : nil))
        #expect(team.pulses.hops == (isAllowed ? [hop(careful, loose)] : []))
    }

    @Test func aMessageWhoseTargetIsRemovedMeanwhileMakesNoPulse() async throws {
        let team = try Team()
        let careful = team.agent(), loose = team.agent(mode: .auto)
        careful.send("long")
        let sending = Task { try? await team.message(from: careful, to: loose) }
        await eventually({ careful.status == .awaitingApproval }, "the user is asked")
        team.store.removeAgent(loose.id)
        try team.answer(careful, .allowOnce)
        await sending.value
        #expect(team.pulses.hops.isEmpty)
    }

    @Test func clearingDropsTheChildsOwnLinkOnly() async throws {
        let team = try Team()
        let lead = team.agent(), worker = team.agent(), helper = team.agent()
        try await team.message(from: lead, to: worker)
        try await team.message(from: worker, to: helper)
        worker.clear()
        #expect([worker, helper].map(\.record.parent) == [nil, worker.id])
        #expect(team.relaunched().sessions.map(\.record.parent) == [nil, nil, worker.id])
        try await team.message(from: helper, to: lead)
        #expect(lead.record.parent == helper.id, "with the link gone, this closes no circle")
    }

    @Test func reopeningAnotherConversationDropsTheLink() async throws {
        let team = try Team()
        let lead = team.agent(), worker = team.agent()
        _ = try await team.harness(of: worker)
        worker.clear()
        try await team.message(from: lead, to: worker)
        await eventually({ worker.status == .idle }, "the message is answered")
        #expect(worker.record.parent == lead.id)
        let earlier = try #require(await team.store.earlierConversations(of: worker).own.first)
        let before = team.pulses.hops
        try await team.store.reopen(earlier, in: worker)
        #expect(worker.record.parent == nil)
        #expect(team.pulses.hops == before)
    }

    @Test func removingAParentFreesItsChildren() async throws {
        let team = try Team()
        let lead = team.agent(), worker = team.agent(), helper = team.agent()
        try await team.message(from: lead, to: worker)
        try await team.message(from: worker, to: helper)
        team.store.removeAgent(lead.id)
        #expect([worker, helper].map(\.record.parent) == [nil, worker.id])
        #expect(team.relaunched().sessions.map(\.record.parent) == [nil, worker.id])
    }

    @Test func removingAWorkspaceFreesTheChildrenInOthers() async throws {
        let team = try Team()
        let lead = team.agent()
        let worker = team.store.createAgent(harness: .claude, model: "small", folder: team.root)
        try await team.message(from: lead, to: worker)
        team.store.removeWorkspace(try #require(team.store.workspaces.first { $0.id == lead.record.workspaceID }))
        #expect(team.store.sessions.map(\.id) == [worker.id])
        #expect(worker.record.parent == nil)
    }

    @Test func aSavedParentThatIsGoneIsDroppedOnLoad() throws {
        let team = try Team()
        let worker = team.agent(), other = team.agent()
        worker.record.parent = AgentID()
        other.record.parent = worker.id
        other.recordChanged()
        #expect(team.relaunched().sessions.map(\.record.parent) == [nil, worker.id])
    }

    @Test func aPulseGoesAwayByItself() async throws {
        let team = try Team()
        let first = team.agent(), second = team.agent()
        team.store.pulse(from: .agent(first.id), to: .agent(second.id))
        #expect(team.store.treePulses.count == 1)
        await eventuallyLong({ team.store.treePulses.isEmpty }, "it expires")
    }

    @Test func aPulseThatExpiresLeavesTheOthers() async throws {
        let team = try Team()
        let first = team.agent(), second = team.agent()
        team.store.pulse(from: .agent(first.id), to: .agent(second.id))
        // One more every moment, so some are always young when the first goes.
        while team.store.treePulses.contains(where: { $0.from == .agent(first.id) }) {
            team.store.pulse(from: .agent(second.id), to: .agent(first.id))
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!team.store.treePulses.isEmpty)
    }

    @Test func anAgentRemembersWhenItsLastTurnStarted() async throws {
        let team = try Team()
        let agent = team.agent()
        #expect(agent.record.lastActive == nil)
        let start = Date.now
        agent.send("one")
        let first = try #require(agent.record.lastActive)
        #expect(first >= start)
        #expect(team.relaunched().session(agent.id)?.record.lastActive == first)
        await eventually({ agent.status == .idle }, "the turn ends")
        agent.send("two")
        #expect(try #require(agent.record.lastActive) > first)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SubagentLifeTests {
    private func states(_ agent: AgentSession) -> [Subagent.Status] { agent.transcript.subagents.map(\.status) }

    @Test func aSubagentPulsesOnceAsItStartsAndOnceAsItEnds() async throws {
        let team = try Team()
        let agent = team.agent()
        let harness = try await team.harness(of: agent)
        var outer = Subagent(id: "outer", title: "Look around"), inner = Subagent(id: "inner", parentID: "outer", title: "Read")
        var halted = Subagent(id: "halted", title: "Wait")
        harness.report(.subagent(outer))
        outer.model = "claude-haiku-5-5"
        harness.report(.subagent(outer))
        harness.report(.subagent(inner))
        inner.status = .failed
        harness.report(.subagent(inner))
        outer.status = .completed
        harness.report(.subagent(outer))
        harness.report(.subagent(outer))
        harness.report(.subagent(halted))
        halted.status = .stopped
        harness.report(.subagent(halted))
        await eventually({ states(agent) == [.completed, .failed, .stopped] }, "all are in")
        let root = AgentTreeNode.ID.agent(agent.id)
        func dot(_ call: String) -> AgentTreeNode.ID { .subagent(owner: agent.id, call: call) }
        #expect(team.pulses.hops == [Hop(root, dot("outer")), Hop(dot("outer"), dot("inner")), Hop(dot("inner"), dot("outer")),
                                     Hop(dot("outer"), root), Hop(root, dot("halted"))])
    }

    /// The ways a harness goes away under an agent that stays.
    enum End: CaseIterable, Sendable { case crash, clear, fastMode, rewind, limit }

    @Test(arguments: End.allCases)
    func aSubagentOutlivesItsTurnButNotItsHarness(end: End) async throws {
        let team = try Team()
        team.store.failoverPolicy = { .once }
        // With nowhere to move to, a limit leaves the agent waiting.
        team.store.usage.block(.codex, until: .now + 3600)
        let agent = team.agent()
        let harness = try await team.harness(of: agent)
        harness.report(.subagent(Subagent(id: "done", title: "Quick", status: .completed)))
        harness.report(.subagent(Subagent(id: "call", title: "Look around")))
        harness.report(.turnCompleted(TurnSummary(finalText: "")))
        harness.report(.notice("after the turn"))
        await eventually({ agent.transcript.items.contains { if case .notice = $0 { true } else { false } } }, "the turn is over")
        #expect(states(agent) == [.completed, .running])
        let before = team.pulses.hops

        switch end {
        case .crash: harness.crash()
        case .clear: agent.clear()
        case .fastMode: agent.setFastMode(true)
        case .rewind: _ = agent.rewind(to: try #require(agent.transcript.items.first?.id))
        case .limit:
            agent.send("long")
            harness.report(.limitReached("Out of usage", resetsAt: .now + 3600))
        }
        func logged() -> [Subagent.Status] {
            agent.log.read().compactMap { if case .subagent(let subagent) = $0, subagent.id == "call" { subagent.status } else { nil } }
        }
        await eventually({ logged() == [.running, .stopped] }, "the log says it stopped")
        #expect(states(agent) == (end == .clear || end == .rewind ? [] : [.completed, .stopped]))
        #expect(team.pulses.hops == before)
        await agent.disconnect()
    }

    /// Its end came after the cut, and the process that ran it is gone.
    @Test func rewindingLeavesNoSubagentRunning() async throws {
        let team = try Team()
        let agent = team.agent()
        let harness = try await team.harness(of: agent)
        harness.report(.subagent(Subagent(id: "call", title: "Look around")))
        await eventually({ states(agent) == [.running] }, "it's running")
        agent.send("two")
        await eventually({ agent.status == .idle && agent.transcript.items.count > 4 }, "the next turn ends")
        harness.report(.subagent(Subagent(id: "call", title: "Look around", status: .completed)))
        await eventually({ states(agent) == [.completed] }, "it finishes")
        let message = try #require(agent.transcript.items.last { if case .user = $0 { true } else { false } })
        #expect(agent.rewind(to: message.id) == "two")
        #expect(states(agent) == [.stopped])
        #expect(states(try #require(team.relaunched().session(agent.id))) == [.stopped])
    }

    @Test func aSubagentCutShortByQuittingIsStoppedOnTheNextLaunch() async throws {
        let team = try Team()
        let agent = team.agent()
        let harness = try await team.harness(of: agent)
        harness.report(.subagent(Subagent(id: "call", title: "Look around")))
        await eventually({ states(agent) == [.running] }, "it's running")
        let relaunched = team.relaunched()
        #expect(states(try #require(relaunched.session(agent.id))) == [.stopped])
        #expect(relaunched.treePulses.isEmpty)
    }

    @Test func aForkLeavesTheSubagentsBehind() async throws {
        let team = try Team()
        let agent = team.agent()
        let harness = try await team.harness(of: agent)
        harness.report(.subagent(Subagent(id: "call", title: "Look around")))
        await eventually({ states(agent) == [.running] }, "it's running")
        let before = team.pulses.hops
        let fork = try #require(team.store.fork(agent.id))
        #expect(fork.transcript.subagents.isEmpty)
        #expect(fork.transcript.items == agent.transcript.items)
        #expect(states(agent) == [.running])
        #expect(team.pulses.hops == before)
    }
}
