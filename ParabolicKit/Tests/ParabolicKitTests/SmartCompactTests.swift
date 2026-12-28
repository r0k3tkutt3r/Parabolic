import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct SmartCompactTests {
    /// One agent whose harness says only what the test has it say.
    @MainActor final class Stage {
        let fakes: FakeHarnesses
        let root: URL
        let store: AgentStore
        let agent: AgentSession
        var limit: Int? = 100_000
        var alerts: [AgentAlert] = []

        init(readsAdditions: Bool = true) throws {
            let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working), .sessionStarted(SessionRef(id: "s"), model: "m")] },
                                                   readsAdditions: readsAdditions))
            self.fakes = fakes
            // Short, for the path of the bridge's socket.
            root = URL(filePath: "/tmp/pb-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = AgentStore(root: root, makeHarness: fakes.make)
            agent = store.createAgent(harness: .claude, model: "haiku", folder: root)
            store.compactAfter = { [unowned self] in limit }
            store.onAlert = { [unowned self] in alerts.append($0) }
            try store.openBridge(shim: URL(filePath: "/unused"))
        }

        var harness: FakeHarness { fakes.all.last! }
        var calls: FakeHarness.Calls { harness.calls.withLock { $0 } }
        var sends: [String] { calls.sends }
        var rows: [Compaction] { agent.transcript.items.compactMap { if case .compaction(let row) = $0 { row } else { nil } } }
        var hasCompacted: Bool { !calls.actions.isEmpty }

        func say(_ events: AgentEvent...) { events.forEach(harness.report) }
        func read(_ tokens: Int) { say(.contextUsage(ContextUsage(usedTokens: tokens, windowTokens: 1_000_000))) }

        /// Starts a turn whose context is this full.
        func work(at tokens: Int = 200_000, on text: String = "do three things") async {
            agent.send(text)
            await eventually({ fakes.all.last.map { $0.calls.withLock { !$0.sends.isEmpty } } == true }, "the turn starts")
            read(tokens)
            await eventually({ agent.transcript.contextUsage?.usedTokens == tokens && agent.status == .working }, "the reading comes")
        }

        @discardableResult func mark(keep: String = "the plan", next: String? = "task three") -> String {
            agent.mark(CompactionNotes(keep: keep, next: next))
        }

        func end(_ text: String = "two done", interrupted: Bool = false, checkpoint: String? = "c1") {
            say(.turnCompleted(TurnSummary(finalText: text, interrupted: interrupted, checkpoint: checkpoint)), .status(.idle))
        }

        /// Ends the compaction as its harness would.
        func finishCompacting(_ result: CompactionResult = .done, to tokens: Int = 36_000) {
            if case .done = result { read(tokens) }
            say(.compactionEnded(result), .turnCompleted(TurnSummary(finalText: "", checkpoint: "summary")), .status(.idle))
        }

        func compact(next: String? = "task three") async {
            await work()
            mark(next: next)
            end()
            await eventually({ hasCompacted && agent.isCompacting }, "it compacts")
        }

        /// Lets everything said so far, and what it leads to, happen.
        func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }
    }

    private static let goOn = "[Parabolic]: The conversation was compacted. Go on with your next step: task three"
    private static let goOnUnchanged = "[Parabolic]: Go on with your next step: task three"

    // MARK: Decisions

    @Test func theLimitOrMostOfTheWindowWhicheverComesFirst() {
        func isFull(_ used: Int, _ window: Int?) -> Bool {
            SmartCompact.isFull(ContextUsage(usedTokens: used, windowTokens: window), limit: 300_000)
        }
        #expect(!isFull(180_879, 258_400) && isFull(180_880, 258_400))
        for window in [600_000, 1_000_000, nil] { #expect(!isFull(299_999, window) && isFull(300_000, window)) }
        #expect(!SmartCompact.isFull(nil, limit: 300_000), "no reading yet")
        #expect(!SmartCompact.isFull(ContextUsage(usedTokens: 900_000, windowTokens: nil), limit: nil), "switched off")
    }

    @Test func tokenCountsAreShort() {
        #expect([950, 36_400, 180_880, 304_499, 999_600, 1_000_000, 1_250_000].map(SmartCompact.tokens)
                == ["950", "36k", "181k", "304k", "1M", "1M", "1.2M"])
    }

    // MARK: Marking

    @Test func aMarkBelowTheLimitDoesNothing() async throws {
        let stage = try Stage()
        await stage.work(at: 50_000)
        #expect(stage.mark() == "No need to compact yet: the context is at 50k tokens. Your notes weren't kept. Carry on.")
        stage.read(200_000)
        stage.end()
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(!stage.hasCompacted && stage.sends.count == 1)
        #expect(stage.alerts.map(\.kind) == [.finished])
    }

    @Test func aMarkSaysWhatHappensNext() async throws {
        let stage = try Stage()
        await stage.work(at: 312_000)
        #expect(stage.mark().hasSuffix("After compacting, you'll be sent on with the next step you gave, so leave it until then."))
        #expect(stage.mark(next: nil).hasSuffix("You gave no next step, so you won't be sent on afterwards."))
        #expect(stage.mark().hasPrefix("The context is at 312k tokens"))
        stage.limit = nil
        #expect(stage.mark() == "The user has turned this off. Carry on.")
    }

    @Test func aMarkHoldsThroughMoreWorkAndTheLastNotesCount() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark(keep: "old", next: "old step")
        stage.say(.toolStarted(ToolCall(id: "t", name: "Bash", inputJSON: "{}", summary: "")),
                  .toolFinished(id: "t", result: ToolResult(output: "", isError: false)))
        stage.mark(keep: "new")
        stage.end()
        await eventually({ stage.hasCompacted }, "it compacts")
        #expect(stage.calls.actions == [.compact(notes: "new")])
        stage.finishCompacting()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.sends.last == Self.goOn)
    }

    @Test(arguments: [
        [AgentEvent.turnCompleted(TurnSummary(finalText: "", interrupted: true))], [.turnFailed("boom")], [.limitReached("Out of usage")],
        [.planProposed(ProposedPlan(id: "p", text: "Plan", reply: .message("Implement the plan."))), .turnCompleted(TurnSummary(finalText: ""))],
    ])
    func aTurnCutOffOrWithAPlanWaitingDropsItsMark(ending: [AgentEvent]) async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        (ending + [.status(.idle)]).forEach(stage.harness.report)
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(!stage.hasCompacted && stage.sends.count == 1 && stage.agent.record.compaction == nil)
    }

    @Test func stopDropsAMarkEvenWhenTheTurnFinishesFirst() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        stage.agent.interrupt()
        stage.end()
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(!stage.hasCompacted && stage.sends.count == 1)
    }

    @Test func onlyTheMainAgentCanMark() async throws {
        let stage = try Stage()
        await stage.work()
        let call = try BridgeCall(tool: "ready_to_compact", arguments: ["keep": "x"])
        await #expect(throws: BridgeError(SmartCompact.subagentRefusal)) {
            try await stage.store.perform(call, for: stage.agent.id, from: BridgeCallOrigin(toolUseID: "a subagent's"))
        }
        #expect(stage.agent.record.compaction == nil)
        _ = try await stage.store.perform(call, for: stage.agent.id, from: BridgeCallOrigin(toolUseID: "own"))
        #expect(stage.agent.record.compaction == .marked(CompactionNotes(keep: "x")))
    }

    @Test func theToolIsOfferedOnlyWhileItsOn() async throws {
        let stage = try Stage()
        func access() throws -> BridgeAccess { try #require(stage.store.bridgeAccess(for: stage.agent.record)) }
        #expect(try access().tools.contains(.readyToCompact) && access().instructions.contains("[Parabolic]:"))
        stage.limit = nil
        #expect(try !access().tools.contains(.readyToCompact) && !access().instructions.contains("[Parabolic]:"))
    }

    // MARK: The turn's end

    @Test func aPauseAlertsNoOneAndTheRealEndDoesOnce() async throws {
        let stage = try Stage()
        let other = stage.store.createAgent(harness: .codex, model: "m", folder: stage.root)
        stage.store.arrange { $0.show(other.id) }
        stage.store.chain(stage.agent.id, to: other.id)
        await stage.work()
        let harness = stage.harness
        stage.mark()
        stage.end()
        await eventually({ stage.agent.isCompacting }, "it compacts")
        #expect(stage.agent.displayState() == .working(.tool(.compacting)))
        stage.finishCompacting()
        await eventually({ harness.calls.withLock { $0.sends.count } == 2 }, "it goes on")
        #expect(stage.alerts.isEmpty && !stage.agent.hasUnseenResult && other.transcript.items.isEmpty)

        harness.report(.turnCompleted(TurnSummary(finalText: "all three done")))
        harness.report(.status(.idle))
        await eventually({ !other.transcript.items.isEmpty }, "the chain sends")
        try await stage.settle()
        #expect(stage.alerts.filter { $0.agentID == stage.agent.id }.map(\.body) == ["Finished: all three done"])
        #expect(stage.agent.hasUnseenResult)
        #expect(other.transcript.items.count { if case .user = $0 { true } else { false } } == 1)
    }

    @Test func aFinishedAgentTellsAtOnceAndThenCompacts() async throws {
        let stage = try Stage()
        let other = stage.store.createAgent(harness: .codex, model: "m", folder: stage.root)
        stage.store.arrange { $0.show(other.id) }
        await stage.compact(next: nil)
        #expect(stage.alerts.map(\.body) == ["Finished: two done"])
        #expect(stage.agent.hasUnseenResult)
        #expect(stage.agent.displayState() == .working(.tool(.compacting)))
        // Seen while it compacts, so the compaction's end would show if it marked the agent again.
        stage.agent.hasUnseenResult = false
        stage.finishCompacting()
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(stage.alerts.count == 1 && !stage.agent.hasUnseenResult && stage.sends.count == 1)
        #expect(stage.agent.displayState() == .finished(isUnseen: false))
        #expect(stage.agent.record.compaction == nil)
    }

    @Test func aContextThatHasRoomAgainGoesOnAtOnce() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        stage.read(40_000)
        stage.end()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.sends.last == Self.goOnUnchanged && !stage.hasCompacted && stage.alerts.isEmpty)
        #expect(stage.rows.map(\.outcome) == [.skipped])
        #expect(OutputFilter.entries(stage.agent.transcript.items).allSatisfy { if case .item(.compaction) = $0 { false } else { true } })
    }

    @Test func switchingItOffAfterTheMarkStillSendsTheAgentOn() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        stage.limit = nil
        stage.end()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(!stage.hasCompacted)
    }

    @Test func aSubagentsOpenRequestHoldsTheCompactionBack() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        stage.say(.subagent(Subagent(id: "sub", title: "helper")),
                  .approvalRequested(Approval(id: ApprovalID("a"), tool: "Bash", summary: "ls", subagent: "sub")))
        stage.end()
        await eventually({ stage.agent.transcript.turnStatus == .idle }, "the turn ends")
        stage.agent.send("typed meanwhile")
        // One Claude starts by itself.
        stage.say(.status(.working), .turnCompleted(TurnSummary(finalText: "noted")), .status(.idle))
        try await stage.settle()
        #expect(!stage.hasCompacted && stage.sends.count == 1 && stage.alerts.count { $0.kind != .approval } == 0)
        stage.agent.respond(to: ApprovalID("a"), .allowOnce)
        await eventually({ stage.hasCompacted }, "the answer lets it compact")
        stage.say(.status(.idle))
        stage.finishCompacting()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.sends.last == "\(Self.goOn)\n\ntyped meanwhile")
    }

    // MARK: While it compacts

    @Test func theNextStepWaitsForTheCompactionsOwnEnd() async throws {
        let stage = try Stage()
        await stage.compact()
        // A turn Claude started when a background subagent reported back, ahead of the compaction.
        stage.say(.status(.working), .assistantMessage(id: "m", text: "the subagent is done"),
                  .turnCompleted(TurnSummary(finalText: "the subagent is done", checkpoint: "c2")), .status(.idle))
        try await stage.settle()
        #expect(stage.sends.count == 1 && stage.agent.isCompacting && stage.agent.status == .working)
        #expect(stage.alerts.isEmpty)
        stage.read(36_000)
        stage.say(.compactionEnded(.done))
        try await stage.settle()
        #expect(stage.sends.count == 1, "its turn is still open")
        stage.say(.turnCompleted(TurnSummary(finalText: "", checkpoint: "summary")), .status(.idle))
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.rows.map(\.title) == ["Compacted, 200k → 36k tokens"])
    }

    @Test func messagesDuringACompactionFollowTheNextStepInOneTurn() async throws {
        let stage = try Stage()
        await stage.work()
        stage.agent.hops = 3
        stage.mark()
        stage.end()
        await eventually({ stage.hasCompacted }, "it compacts")
        stage.agent.send("also fix the typo")
        stage.agent.deliver(AgentMessage(text: "[from Bob]: hi", hops: 5))
        try await stage.settle()
        #expect(stage.sends.count == 1)
        stage.finishCompacting()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.sends.last == "\(Self.goOn)\n\nalso fix the typo\n\n[from Bob]: hi")
        #expect(stage.agent.hops == 0, "the user had a part in it")
        #expect(stage.agent.record.inbox == nil)
    }

    @Test func thePassCountAndSendersCarryOverTheCompaction() async throws {
        let stage = try Stage()
        let sender = AgentID()
        await stage.work()
        (stage.agent.hops, stage.agent.senders) = (3, [sender])
        stage.mark()
        stage.end()
        await eventually({ stage.hasCompacted }, "it compacts")
        #expect(stage.agent.hops == 3)
        stage.finishCompacting()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        #expect(stage.agent.hops == 3 && stage.agent.senders == [sender])
    }

    @Test func aFailedCompactionStillSendsTheAgentOnOnce() async throws {
        let stage = try Stage()
        await stage.compact()
        stage.say(.compactionEnded(.failed("Not enough messages to compact.")), .assistantMessage(id: "x", text: "Not enough messages to compact."),
                  .turnCompleted(TurnSummary(finalText: "Not enough messages to compact.")), .status(.idle))
        await eventually({ stage.sends.count == 2 }, "it goes on")
        try await stage.settle()
        #expect(stage.sends.last == Self.goOnUnchanged && stage.sends.count == 2 && stage.alerts.isEmpty)
        #expect(stage.rows.map(\.outcome) == [.failed("Not enough messages to compact.")])
        #expect(!stage.agent.transcript.items.contains { if case .assistant = $0 { true } else { false } }, "the row says it")
        #expect(stage.mark().hasPrefix("The context is at"), "it can mark again")
    }

    @Test func aHarnessThatDiesCompactingLeavesAFinishedAgentFinished() async throws {
        let stage = try Stage()
        await stage.compact(next: nil)
        stage.harness.crash()
        await eventually({ !stage.agent.isCompacting && stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(stage.rows.map(\.outcome) == [.failed("died")])
        #expect(stage.agent.displayState() == .finished(isUnseen: true))
        #expect(stage.alerts.count == 1)
    }

    @Test func aHarnessThatDiesCompactingIsReplacedForTheNextStep() async throws {
        let stage = try Stage()
        await stage.compact()
        stage.harness.crash()
        await eventually({ stage.fakes.all.count == 2 && stage.sends == [Self.goOnUnchanged] }, "another goes on")
        #expect(stage.calls.starts.first?.resume == SessionRef(id: "s"))
        #expect(stage.alerts.isEmpty)
    }

    @Test func stopDuringACompactionLeavesTheAgentStopped() async throws {
        let stage = try Stage()
        await stage.compact()
        stage.agent.interrupt()
        await eventually({ stage.calls.interrupts == 1 }, "the harness is told")
        stage.finishCompacting(.failed("API Error: Request was aborted."))
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(stage.sends.count == 1 && stage.rows.map(\.outcome) == [.stopped])
        #expect(stage.agent.displayState() == .stopped)
        guard case .item(.turnEnd(_, let end))? = OutputFilter.entries(stage.agent.transcript.items).last else {
            Issue.record("nothing shows that the work ended")
            return
        }
        #expect(end.interrupted, "and it holds the files the work changed")
    }

    @Test func theSizeAfterwardsIsTheLastReadingBeforeTheNextResponse() async throws {
        let stage = try Stage()
        await stage.compact()
        // Asked for by the paused turn.
        stage.read(201_000)
        stage.say(.compactionEnded(.done), .turnCompleted(TurnSummary(finalText: "", checkpoint: "summary")), .status(.idle))
        await eventually({ stage.sends.count == 2 }, "it goes on")
        stage.read(36_000)
        stage.say(.assistantDelta(id: "m", text: "On"))
        stage.read(50_000)
        await eventually({ stage.agent.transcript.contextUsage?.usedTokens == 50_000 }, "all read")
        #expect(stage.rows.map(\.after) == [36_000])
    }

    @Test func rewindingPastACompactionKeepsTheConversation() async throws {
        let stage = try Stage()
        await stage.compact(next: nil)
        stage.say(.compactionEnded(.failed("no")), .turnFailed("no"), .status(.idle))
        await eventually({ stage.agent.status == .idle }, "it ends")
        stage.agent.send("later")
        let later = try #require(stage.agent.transcript.items.last?.id)
        await eventually({ stage.sends.count == 2 }, "sent")
        stage.end()
        await eventually({ stage.agent.status == .idle }, "answered")
        _ = stage.agent.rewind(to: later)
        #expect(stage.agent.record.branch?.upTo == "c1", "the harness gave the failed compaction no checkpoint")
    }

    @Test func clearingDuringACompactionForgetsIt() async throws {
        let stage = try Stage()
        await stage.compact()
        stage.agent.clear()
        try await stage.settle()
        #expect(stage.agent.record.compaction == nil && stage.agent.transcript.items.isEmpty && stage.agent.status == .idle)
        #expect(stage.fakes.all.count == 1, "nothing goes on")
        let left = stage.agent.log.conversations(harness: .claude, model: "haiku").first
        #expect(Transcript(replaying: left?.events ?? []).items.contains { if case .compaction(let row) = $0 { row.outcome == .stopped } else { false } })
    }

    // MARK: Quitting

    private func relaunch(_ stage: Stage) throws -> (AgentStore, FakeHarnesses, AgentSession) {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let store = AgentStore(root: stage.root, makeHarness: fakes.make)
        return (store, fakes, try #require(store.session(stage.agent.id)))
    }

    @Test func quittingDuringACompactionSendsTheNextStepAfterwards() async throws {
        let stage = try Stage()
        await stage.compact()
        let (store, fakes, agent) = try relaunch(stage)
        store.releaseInboxes()
        await eventually({ fakes.all.first?.calls.withLock { $0.sends } == [Self.goOnUnchanged] }, "it goes on")
        try await stage.settle()
        #expect(fakes.all.first?.calls.withLock { $0.actions } == [], "without compacting again")
        #expect(!agent.hasUnseenResult)
        #expect(!agent.transcript.items.contains { if case .failure = $0 { true } else { false } })
        #expect(agent.transcript.items.contains { if case .compaction(let row) = $0 { row.outcome == .stopped } else { false } })
    }

    @Test func aMarkFromATurnThatQuittingCutOffIsGone() async throws {
        let stage = try Stage()
        await stage.work()
        stage.mark()
        let (store, fakes, agent) = try relaunch(stage)
        store.releaseInboxes()
        try await stage.settle()
        #expect(agent.record.compaction == nil && fakes.all.isEmpty)
    }

    @Test func quittingWhileAFinishedAgentCompactsLeavesItFinished() async throws {
        let stage = try Stage()
        await stage.compact(next: nil)
        let (store, fakes, agent) = try relaunch(stage)
        store.releaseInboxes()
        try await stage.settle()
        #expect(agent.displayState() == .finished(isUnseen: true) && agent.record.compaction == nil && fakes.all.isEmpty)
    }

    // MARK: Limits

    private func pair(_ policy: FailoverPolicy) throws -> FailoverTests.Pair {
        let pair = try FailoverTests.Pair()
        pair.policy = policy
        pair.store.compactAfter = { 100_000 }
        return pair
    }

    private func compact(_ pair: FailoverTests.Pair, next: String?) async throws -> (AgentSession, FakeHarness) {
        let agent = pair.agent()
        agent.send("do three things")
        await eventually({ agent.record.sessionID != nil }, "it works")
        let harness = try #require(pair.claude.all.first)
        harness.report(.contextUsage(ContextUsage(usedTokens: 200_000, windowTokens: nil)))
        await eventually({ agent.transcript.contextUsage != nil }, "read")
        _ = agent.mark(CompactionNotes(keep: "the parser is in p.swift", next: next))
        harness.report(.turnCompleted(TurnSummary(finalText: "two done")))
        harness.report(.status(.idle))
        await eventually({ agent.isCompacting }, "it compacts")
        for event: AgentEvent in [.compactionEnded(.limitReached("Out of usage", resetsAt: .distantFuture)),
                                  .turnCompleted(TurnSummary(finalText: "Out of usage")), .status(.idle)] { harness.report(event) }
        await eventually({ !agent.isCompacting }, "the limit stops it")
        return (agent, harness)
    }

    @Test func aLimitHandsTheNextStepToTheOtherHarness() async throws {
        let pair = try pair(.pingPong)
        let (agent, _) = try await compact(pair, next: "task three")
        await eventually({ pair.codex.all.first?.calls.withLock { $0.sends.count } == 1 }, "Codex takes over")
        let brief = try #require(pair.codex.all.first?.calls.withLock { $0.sends.first })
        #expect(brief.contains("## Current request\n\ndo three things"))
        #expect(brief.contains("task three") && brief.contains("the parser is in p.swift"))
        #expect(agent.record.compaction == nil && pair.alerts.isEmpty)
    }

    @Test func aLimitWithNoOneToTakeOverIsNewsOnce() async throws {
        let pair = try pair(.off)
        let (agent, harness) = try await compact(pair, next: "task three")
        try await Task.sleep(for: .milliseconds(60))
        #expect(pair.alerts.map(\.kind) == [.failed] && agent.status == .idle)
        #expect(harness.calls.withLock { $0.sends.count } == 1)
    }

    @Test func aLimitOnAFinishedAgentsCompactionMovesNothing() async throws {
        let pair = try pair(.pingPong)
        let (agent, _) = try await compact(pair, next: nil)
        await eventually({ agent.status == .idle }, "it ends")
        try await Task.sleep(for: .milliseconds(60))
        #expect(pair.codex.all.isEmpty && agent.record.wait == nil && agent.record.harness == .claude)
        #expect(agent.displayState() == .finished(isUnseen: true) && pair.alerts.map(\.kind) == [.finished])
    }

    @Test func theNextStepWaitsOutALimitOverARelaunch() async throws {
        let pair = try pair(.once)
        pair.store.usage.block(.codex, until: .now + 1000)
        let (agent, _) = try await compact(pair, next: "task three")
        await eventually({ agent.status == .waitingForReset }, "it waits")

        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let store = AgentStore(root: pair.root, makeHarness: fakes.make)
        store.failoverPolicy = { .once }
        store.usage.unblock(.claude)
        store.releaseInboxes()
        await eventually({ fakes.all.first?.calls.withLock { !$0.sends.isEmpty } == true }, "it goes on")
        #expect(fakes.all.first?.calls.withLock { $0.sends }
                == ["[Parabolic]: The usage limit that stopped the compaction has reset. Go on with your next step: task three"])
    }

    @Test func givingUpOnTheNextStepLeavesTheAgentStopped() async throws {
        let pair = try pair(.once)
        pair.store.usage.block(.codex, until: .now + 1000)
        let (agent, _) = try await compact(pair, next: "task three")
        await eventually({ agent.status == .waitingForReset }, "it waits")
        agent.interrupt()
        #expect(agent.status == .idle && agent.record.compaction == nil)
        #expect(agent.displayState() != .finished(isUnseen: false) && agent.displayState() != .finished(isUnseen: true), "its work isn't done")
    }

    // MARK: Held back, late and cut short

    /// A subagent's request holds the compaction back once the turn has ended.
    private static let ask: [AgentEvent] = [
        .subagent(Subagent(id: "sub", title: "helper")),
        .approvalRequested(Approval(id: ApprovalID("a"), tool: "Bash", summary: "ls", subagent: "sub")),
    ]

    private func holdBack(_ stage: Stage, on text: String = "do three things") async {
        await stage.work(on: text)
        stage.mark()
        Self.ask.forEach(stage.harness.report)
        stage.end()
        await eventually({ stage.agent.record.compaction?.isDue == true }, "the turn ends")
        #expect(!stage.hasCompacted)
    }

    @Test(arguments: ["task three", nil] as [String?]) func quittingKeepsWhatTheUserTyped(next: String?) async throws {
        let stage = try Stage()
        await stage.compact(next: next)
        stage.agent.send("also fix the typo")
        let fakes = FakeHarnesses()
        let store = AgentStore(root: stage.root, makeHarness: fakes.make)
        store.releaseInboxes()
        await eventually({ fakes.all.first?.calls.withLock { !$0.sends.isEmpty } == true }, "it goes on")
        #expect(fakes.all.first?.calls.withLock { $0.sends }
                == [[next.map { "[Parabolic]: Go on with your next step: \($0)" }, "also fix the typo"].compactMap(\.self).joined(separator: "\n\n")])
    }

    @Test func aPlanTheUserPassedOverHoldsNothingBack() async throws {
        let stage = try Stage()
        await stage.work(on: "plan it")
        stage.say(.planProposed(ProposedPlan(id: "p", text: "Plan", reply: .message("Implement the plan."))))
        stage.end("here is the plan")
        await eventually({ stage.agent.status == .idle }, "planned")
        stage.agent.send("good, but do these three tasks")
        await eventually({ stage.sends.count == 2 && stage.agent.status == .working }, "sent")
        stage.mark()
        stage.end()
        await eventually({ stage.hasCompacted }, "it compacts")
    }

    @Test func aMarkThatComesAfterItsTurnIsNotKept() async throws {
        let stage = try Stage()
        await stage.work()
        stage.end(interrupted: true)
        await eventually({ stage.agent.status == .idle }, "stopped")
        #expect(stage.mark(next: "stale step") == SmartCompact.turnOver)
        #expect(stage.agent.record.compaction == nil)
    }

    @Test func aMarkMadeAfterStopIsNotKept() async throws {
        let stage = try Stage()
        await stage.work()
        stage.agent.interrupt()
        #expect(stage.mark() == SmartCompact.turnOver)
        stage.end()
        await eventually({ stage.agent.status == .idle }, "ends")
        stage.agent.send("go on")
        await eventually({ stage.sends.count == 2 && stage.agent.status == .working }, "the next turn starts")
        #expect(stage.mark() != SmartCompact.turnOver, "Stop is over with its turn")
    }

    @Test func aHarnessThatDiesWhileTheCompactionIsHeldBackRaisesNoAlarm() async throws {
        let stage = try Stage()
        await holdBack(stage)
        stage.harness.crash()
        await eventually({ stage.fakes.all.count == 2 && stage.hasCompacted }, "another compacts")
        stage.finishCompacting()
        await eventually({ stage.sends.count == 1 }, "goes on")
        stage.end("all three done")
        await eventually({ stage.agent.status == .idle }, "ends")
        #expect(stage.alerts.filter { $0.kind != .approval }.map(\.body) == ["Finished: all three done"])
    }

    @Test func aRequestStoppedAtAPauseIsNotTheCurrentOneInTheBrief() async throws {
        let stage = try Stage()
        await holdBack(stage, on: "OLD REQUEST")
        stage.agent.interrupt()
        stage.agent.send("NEW REQUEST")
        let brief = Handoff.brief(of: stage.agent.log.read(), from: .claude).text
        #expect(brief.contains("## Current request\n\nNEW REQUEST"))
        #expect(!brief.contains("task three"))
    }

    @Test(arguments: [false, true]) func aLimitBeforeTheHeldCompactionTakesTheNextStepAlong(relaunched: Bool) async throws {
        var pair = try FailoverTests.Pair()
        pair.store.compactAfter = { 100_000 }
        let agent = pair.agent()
        agent.send("do three things")
        await eventually({ agent.record.sessionID != nil }, "works")
        let claude = try #require(pair.claude.all.first)
        claude.report(.contextUsage(ContextUsage(usedTokens: 200_000, windowTokens: nil)))
        await eventually({ agent.transcript.contextUsage != nil }, "read")
        _ = agent.mark(CompactionNotes(keep: "KEEP", next: "task three"))
        (Self.ask + [.turnCompleted(TurnSummary(finalText: "two done")), .status(.idle)]).forEach(claude.report)
        await eventually({ agent.record.compaction?.isDue == true && agent.transcript.turnStatus == .idle }, "held back")
        if relaunched {
            pair = try FailoverTests.Pair(root: pair.root)
            pair.store.releaseInboxes()
            await eventually({ pair.claude.all.first?.calls.withLock { $0.sends.count } == 1 }, "goes on")
        }
        // Without a relaunch, this is a turn Claude started by itself.
        let last = try #require(pair.claude.all.last)
        [.status(.working), .limitReached("Out of usage", resetsAt: .distantFuture), .status(.idle)].forEach(last.report)
        await eventually({ pair.codex.all.first?.calls.withLock { $0.sends.count } == 1 }, "Codex takes over")
        let brief = try #require(pair.codex.all.first?.calls.withLock { $0.sends.first })
        #expect(brief.contains("task three") && brief.contains("KEEP"))
    }

    @Test func aPauseThatNothingFollowsReadsAsStopped() {
        let events: [AgentEvent] = [.userMessage(id: "u", text: "go"), .turnCompleted(TurnSummary(finalText: "", role: .pause)),
                                    .turnCompleted(TurnSummary(finalText: "", role: .compaction)), .status(.idle)]
        #expect(AgentDisplayState(transcript: Transcript(replaying: events)) == .stopped)
    }

    // MARK: The brief

    @Test func aBriefAfterAPauseCarriesTheUnfinishedRequest() {
        func brief(_ later: [AgentEvent]) -> String {
            let notes = CompactionNotes(keep: "notes to keep", next: "task three")
            return Handoff.brief(of: [
                .userMessage(id: "0", text: "older request"), .turnCompleted(TurnSummary(finalText: "")),
                .userMessage(id: "1", text: "do three things"), .turnCompleted(TurnSummary(finalText: "", role: .pause)),
                .compaction(Compaction(id: "c", notes: notes, before: 1, after: 1, outcome: .done)),
                .turnCompleted(TurnSummary(finalText: "", role: .compaction)),
            ] + later, from: .claude).text
        }
        let paused = brief([])
        #expect(paused.contains("## Current request\n\ndo three things\n\n## Next step") && paused.contains("task three"))
        #expect(paused.contains("notes to keep"))
        let finished = brief([.turnCompleted(TurnSummary(finalText: "")), .userMessage(id: "2", text: "something new")])
        #expect(finished.contains("## Current request\n\nsomething new") && !finished.contains("## Next step"))
    }

    // MARK: The reminder

    private static let bash = AgentEvent.toolStarted(ToolCall(id: "t", name: "Bash", inputJSON: "{}", summary: ""))

    @Test func theReminderGoesOutOnceATurnWhileACallRuns() async throws {
        let stage = try Stage()
        await stage.work()
        try await stage.settle()
        #expect(stage.calls.additions.isEmpty, "no call to keep the turn going")
        stage.say(Self.bash)
        await eventually({ stage.calls.additions.count == 1 }, "reminded")
        #expect(stage.calls.additions == [SmartCompact.reminder(usedTokens: 200_000)])
        stage.read(210_000)
        try await stage.settle()
        #expect(stage.calls.additions.count == 1)
        let items = stage.agent.transcript.items
        #expect(items.contains { if case .told = $0 { true } else { false } })
        #expect(items.count { if case .user = $0 { true } else { false } } == 1)
        #expect(!OutputFilter.entries(items).contains { if case .item(.told) = $0 { true } else { false } })

        stage.end()
        await eventually({ stage.agent.status == .idle }, "it ends")
        await stage.work(at: 220_000, on: "more")
        stage.say(.toolStarted(ToolCall(id: "t2", name: "Bash", inputJSON: "{}", summary: "")))
        await eventually({ stage.calls.additions.count == 2 }, "again in the next turn")
    }

    @Test func aReadingAfterTheLastCallRemindsNoOne() async throws {
        let stage = try Stage()
        await stage.work(at: 50_000)
        stage.say(Self.bash, .toolFinished(id: "t", result: ToolResult(output: "", isError: false)))
        stage.read(200_000)
        stage.end()
        await eventually({ stage.agent.status == .idle }, "it ends")
        try await stage.settle()
        #expect(stage.calls.additions.isEmpty)
    }

    @Test func aSubagentsCallAMarkOrAMissingToolMeanNoReminder() async throws {
        let stage = try Stage()
        await stage.work()
        stage.say(.toolStarted(ToolCall(id: "c", name: "Bash", inputJSON: "{}", summary: "", parentID: "gone")))
        try await stage.settle()
        #expect(stage.calls.additions.isEmpty, "a subagent's call keeps no turn going")
        stage.mark()
        stage.say(Self.bash)
        try await stage.settle()
        #expect(stage.calls.additions.isEmpty, "marked")

        let without = try Stage()
        without.limit = nil
        await without.work()
        without.limit = 100_000
        without.say(Self.bash)
        try await without.settle()
        #expect(without.calls.additions.isEmpty, "its connection has no tool to call")
    }

    @Test func aReminderNobodyReadIsTriedAgain() async throws {
        let stage = try Stage(readsAdditions: false)
        await stage.work()
        stage.say(Self.bash)
        await eventually({ stage.calls.additions.count == 1 }, "tried")
        try await stage.settle()
        stage.read(210_000)
        await eventually({ stage.calls.additions.count == 2 }, "tried again")
        #expect(!stage.agent.transcript.items.contains { if case .told = $0 { true } else { false } })
    }

    // MARK: What shows

    @Test func oneRowStandsForTheWholeCompaction() async throws {
        let stage = try Stage()
        await stage.work()
        let mark = ToolCall(id: "mark", name: BridgeTool.readyToCompact.qualifiedName, inputJSON: "{}", summary: "")
        stage.say(.toolStarted(mark), .toolFinished(id: "mark", result: ToolResult(output: "", isError: false)))
        stage.mark()
        stage.end()
        await eventually({ stage.hasCompacted }, "it compacts")
        stage.say(.toolStarted(ToolCall(id: "card", name: "Compact", inputJSON: "{}", summary: "")),
                  .toolFinished(id: "card", result: ToolResult(output: "", isError: false)))
        stage.finishCompacting()
        await eventually({ stage.sends.count == 2 }, "it goes on")
        stage.say(.toolStarted(ToolCall(id: "own", name: "Compact", inputJSON: "{}", summary: "")),
                  .toolFinished(id: "own", result: ToolResult(output: "", isError: false)))
        stage.end("all done")
        await eventually({ stage.agent.status == .idle }, "it ends")
        let items = stage.agent.transcript.items
        let shown = OutputFilter.entries(items).map(\.id)
        #expect(shown.count == 4 && shown[1] == "compaction-\(stage.rows[0].id)" && shown[2] == "own" && shown[3].hasPrefix("turn"),
                "the message, the row, the CLI's own compaction and the real end: \(shown)")
        let raw = Set(OutputFilter.entries(items, raw: true).map(\.id))
        #expect(raw.isSuperset(of: ["mark", "card", "own"]) && raw.count == items.count)
        #expect(TranscriptSearch.find("the plan", in: items).count == 1, "the notes can be found")
        #expect(TranscriptSearch.find("[Parabolic]", in: items).isEmpty, "but nothing that isn't shown")
    }

    @Test func aSubagentsRefusedMarkShowsOnlyInRawOutput() {
        let mark = BridgeTool.readyToCompact.qualifiedName
        let items = Transcript(replaying: [
            .toolStarted(ToolCall(id: "a", name: "Agent", inputJSON: "{}", summary: "helper")),
            .toolStarted(ToolCall(id: "m", name: mark, inputJSON: "{}", summary: "", parentID: "a")),
            .toolStarted(ToolCall(id: "b", name: "Bash", inputJSON: "{}", summary: "", parentID: "a")),
        ]).items
        guard case .tool(let card)? = OutputFilter.visible(items).first else { Issue.record("the subagent is gone"); return }
        #expect(card.children.map(\.call.id) == ["b"])
    }

    @Test func theContextMeterSaysWhenItCompacts() async throws {
        let stage = try Stage()
        stage.limit = 300_000
        await stage.work(at: 50_000)
        #expect(stage.agent.compactionPlan == "Compacts at a stopping point after 300k tokens")
        stage.say(.contextUsage(ContextUsage(usedTokens: 50_000, windowTokens: 258_400)))
        await eventually({ stage.agent.compactionPlan == "Compacts at a stopping point after 181k tokens" }, "the window's share")
        stage.read(310_000)
        await eventually({ stage.agent.compactionPlan == "Compacts at the agent's next stopping point" }, "over")
        stage.mark()
        #expect(stage.agent.compactionPlan == "Compacts when this turn ends")
        stage.limit = nil
        #expect(stage.agent.compactionPlan == nil)
    }

    @Test func aRecordSavedBeforeThisStillLoads() async throws {
        let stage = try Stage()
        let record = try JSONEncoder().encode(stage.agent.record)
        #expect(!String(decoding: record, as: UTF8.self).contains("compaction"))
        #expect(try JSONDecoder().decode(TurnSummary.self, from: Data(#"{"finalText":"x","interrupted":false}"#.utf8)).role == nil)
    }
}

/// The harnesses' side, from what the CLIs really wrote.
@Suite(.timeLimit(.minutes(1))) struct CompactionHarnessTests {
    private func ends(_ fixture: String) throws -> [String] {
        try Fixture.claudeEvents(fixture).filter {
            switch $0 {
            case .compactionEnded, .turnCompleted, .turnFailed, .limitReached, .assistantMessage: true
            default: false
            }
        }.map(label).map { String($0.prefix(60)) }
    }

    @Test func claudeNamesTheReasonItRefusedACompaction() throws {
        let events = try Fixture.claudeEvents("compact-refused.jsonl")
        let results = events.compactMap { if case .compactionEnded(let result) = $0 { result } else { nil } }
        #expect(results == [.failed("Error: No messages to compact"), .done, .failed("Not enough messages to compact.")])
        for (i, event) in events.enumerated() {
            guard case .compactionEnded = event else { continue }
            let next = events[(i + 1)...].first { if case .turnCompleted = $0 { true } else { false } }
            #expect(next != nil, "each is followed by its turn's end")
        }
        #expect(try ends("compact-refused.jsonl").count { $0.hasPrefix("compactionEnded") } == 3, "an ordinary turn is none")
    }

    @Test func aStoppedClaudeCompactionFailsAndSaysSoOnce() throws {
        let events = try Fixture.claudeEvents("compact-stopped.jsonl")
        let results = events.compactMap { if case .compactionEnded(let result) = $0 { result } else { nil } }
        #expect(results == [.failed("API Error: Request was aborted."), .done])
        #expect(events.count { $0.isMessage("Compaction canceled.") } == 1, "the next compaction repeats the line")
    }

    @Test func anAutomaticCompactionsFailureIsForgottenWithItsTurn() {
        var parser = ClaudeEventParser()
        let events = [
            #"{"type":"system","subtype":"status","status":"compacting"}"#,
            #"{"type":"system","subtype":"status","status":null,"compact_result":"failed","compact_error":"old"}"#,
            #"{"type":"result","is_error":false,"result":"done"}"#,
            #"{"type":"result","is_error":false,"result":"new","local_command":"compact"}"#,
        ].flatMap { parser.parse(line: $0) }
        #expect(events.contains(.compactionEnded(.failed("new"))))
    }

    @Test func aLimitThatStopsClaudesCompactionIsALimit() throws {
        let result = try Fixture.claudeEvents("compact-limit.jsonl").compactMap { if case .compactionEnded(let result) = $0 { result } else { nil } }
        guard case .limitReached(let reason, let reset)? = result.first else { Issue.record("not a limit: \(result)"); return }
        #expect(result.count == 1 && reason.contains("5-hour limit") && reset == Date(timeIntervalSince1970: 4_102_444_800))
    }

    @Test func claudeReadsTheContextWithEachResponseOfItsOwn() throws {
        var control = ClaudeControl()
        func asks(_ line: String) throws -> [JSONValue?] {
            control.receive(try #require(ClaudeLine(json: line))).map { $0["request"]?["subtype"] }
        }
        #expect(try asks(#"{"type":"assistant","message":{"content":[]}}"#) == ["get_context_usage"])
        #expect(try asks(#"{"type":"assistant","parent_tool_use_id":"x","message":{"content":[]}}"#) == [])
        #expect(try asks(#"{"type":"system","subtype":"status","status":null,"compact_result":"success"}"#) == ["get_context_usage"])
    }

    @Test func claudeWillReadMoreOnlyWhileACallOfItsOwnRuns() throws {
        var control = ClaudeControl()
        func hear(_ line: String) throws { _ = control.receive(try #require(ClaudeLine(json: line))) }
        try hear(#"{"type":"assistant","parent_tool_use_id":"x","message":{"content":[{"type":"tool_use","id":"sub","name":"Bash"}]}}"#)
        #expect(!control.willCallModelAgain)
        try hear(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"a","name":"Bash"},{"type":"tool_use","id":"b","name":"Read"}]}}"#)
        try hear(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a"}]}}"#)
        #expect(control.willCallModelAgain)
        try hear(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b"}]}}"#)
        #expect(!control.willCallModelAgain)
    }

    /// The origins of the captured calls: the agent's own, then its subagent's.
    private func callers(_ lines: [String]) throws -> [BridgeCallOrigin] {
        try lines.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
            .filter { $0["method"] == "tools/call" }.map { BridgeCallOrigin(meta: try #require($0["params"]?["_meta"])) }
    }

    @Test func claudesStreamTellsWhoseCallItIs() throws {
        let lines = try Fixture.lines("../callers/claude.jsonl")
        var control = ClaudeControl()
        for line in lines { if let line = ClaudeLine(json: line) { _ = control.receive(line) } }
        let origins = try callers(lines)
        #expect(try origins.map { control.marks[try #require($0.toolUseID)] } == [true, false])
    }

    @Test func aCallClaudeNeverMentionsIsRefusedInTime() async throws {
        let harness = ClaudeHarness(pidsFile: try temporaryRoot().appending(path: "pids"))
        let start = ContinuousClock.now
        #expect(await !harness.isOwnCall(BridgeCallOrigin(toolUseID: "toolu_unseen")))
        let waited = ContinuousClock.now - start
        #expect(waited >= ClaudeHarness.lineWait && waited < ClaudeHarness.lineWait * 3)
        #expect(await !harness.isOwnCall(BridgeCallOrigin()))
    }

    @Test func codexsThreadTellsWhoseCallItIs() async throws {
        let text = try String(contentsOf: CodexFixture.dir.appending(path: "../callers/codex.jsonl"), encoding: .utf8)
        let origins = try callers(text.split(separator: "\n").map(String.init))
        let own = try #require(origins.first?.threadID)
        let (harness, _) = try await FakeCodex().harness(resume: own)
        var answers: [Bool] = []
        for origin in origins + [BridgeCallOrigin()] { answers.append(await harness.isOwnCall(origin)) }
        #expect(answers == [true, false, false])
        await harness.stop()
    }

    @Test func codexsNotesAreInTheHistoryBeforeTheTurnsEndIsTold() async throws {
        let (harness, _) = try await FakeCodex().harness()
        try await harness.perform(.compact(notes: "HERON-19"))
        let heard = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(heard.suffix(2) == ["compactionEnded done", "turnCompleted interrupted=false "])
        // Sent the moment the end is heard, as a session does.
        try await harness.send(UserInput(text: "injected"))
        let answer = await collect(harness.events, until: isTurnEnd).map(label).last ?? ""
        #expect(answer.contains("HERON-19") && answer.contains(#""role": "developer""#))
        await harness.stop()
    }

    @Test func codexsNotesOpenTheNextTurnWhenTheHistoryRefusesThem() async throws {
        let (harness, _) = try await FakeCodex().harness()
        try await harness.send(UserInput(text: "refuse-injection"))
        _ = await collect(harness.events, until: isTurnEnd)
        try await harness.perform(.compact(notes: "HERON-19"))
        #expect(await collect(harness.events, until: isTurnEnd).map(label).contains("compactionEnded done"))
        var inputs: [Bool] = []
        for _ in 0..<2 {
            try await harness.send(UserInput(text: "params"))
            inputs.append(await collect(harness.events, until: isTurnEnd).map(label).last?.contains("HERON-19") == true)
        }
        #expect(inputs == [true, false], "once")
        await harness.stop()
    }

    @Test func codexAddsNothingWithoutATurn() async throws {
        let (harness, _) = try await FakeCodex().harness()
        #expect(try await !harness.addToTurn("remember"))
        try await harness.send(UserInput(text: "ghost"))
        #expect(try await !harness.addToTurn("remember"), "the turn is over, though word of it hasn't come")
        try await harness.send(UserInput(text: "approve"))
        #expect(try await harness.addToTurn("remember"))
        await harness.stop()
    }

    @Test func aStoppedCodexCompactionIsNoSuccess() async throws {
        let (harness, _) = try await FakeCodex().harness()
        try await harness.send(UserInput(text: "slow-compaction"))
        _ = await collect(harness.events, until: isTurnEnd)
        try await harness.perform(.compact(notes: "x"))
        try await harness.interrupt()
        #expect(await collect(harness.events, until: isTurnEnd).map(label).contains(#"compactionEnded failed("The compaction was stopped.")"#))
        await harness.stop()
    }
}

extension AgentEvent {
    fileprivate func isMessage(_ text: String) -> Bool { if case .assistantMessage(_, text) = self { true } else { false } }
}

private extension PendingCompaction {
    var isDue: Bool { if case .due = self { true } else { false } }
}
