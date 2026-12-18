import Foundation
import Testing
@testable import ParabolicKit

/// Rewind, fork, rename, questions, plans and attachments, through the store and a fake harness.
@MainActor @Suite struct SessionControlTests {
    private func agentAfterTwoTurns(_ fakes: FakeHarnesses = FakeHarnesses()) async throws -> (AgentStore, AgentSession, URL) {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("one")
        await eventually({ agent.status == .idle && agent.record.sessionID == "sess-1" }, "first turn finishes")
        agent.send("two")
        await eventually({ agent.transcript.items.count == 6 && agent.status == .idle }, "second turn finishes")
        return (store, agent, root)
    }

    private func userRows(_ agent: AgentSession) -> [(id: String, text: String)] {
        agent.transcript.items.compactMap { if case .user(let id, let text, _) = $0 { (id, text) } else { nil } }
    }

    @Test func rewindingGoesOnFromTheTurnBeforeTheMessage() async throws {
        let fakes = FakeHarnesses()
        let (store, agent, root) = try await agentAfterTwoTurns(fakes)
        let second = try #require(userRows(agent).last)

        #expect(agent.rewind(to: second.id) == "two", "the text goes back to the composer")
        #expect(agent.transcript.items.count == 3, "the message and its turn are gone")
        #expect(agent.record.branch == SessionBranch(from: SessionRef(id: "sess-1"), upTo: "after one"))
        await eventually({ fakes.all.first?.calls.withLock { $0.stopped } == true }, "the old process stops")
        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(reopened.transcript.items == agent.transcript.items, "the rewind persists")

        agent.send("two again")
        await eventually({ fakes.all.count == 2 && agent.status == .idle }, "the next turn runs on a new process")
        let start = try #require(fakes.all.last?.calls.withLock { $0.starts.first })
        #expect(start.branch == SessionBranch(from: SessionRef(id: "sess-1"), upTo: "after one"))
        #expect(start.resume == nil)
        #expect(agent.record.branch == nil, "the new session reported itself")
        #expect(store.session(agent.id)?.record.sessionID == "sess-1")
    }

    @Test func rewindingToTheFirstMessageStartsOver() async throws {
        let (_, agent, _) = try await agentAfterTwoTurns()
        let first = try #require(userRows(agent).first)
        #expect(agent.rewind(to: first.id) == "one")
        #expect(agent.transcript.items.isEmpty)
        #expect(agent.record.sessionID == nil && agent.record.branch == nil)
    }

    @Test func onlyAUserMessageBetweenTurnsCanBeRewoundTo() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "long" ? [.status(.working), .sessionStarted(SessionRef(id: session), model: "m")] : FakeBehavior.echo(text, session)
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("long")
        await eventually({ agent.record.sessionID != nil }, "turn under way")
        let row = try #require(userRows(agent).first)
        #expect(agent.rewind(to: row.id) == nil, "not mid-turn")
        #expect(agent.rewind(to: "no-such-row") == nil)
    }

    @Test func aBranchThatNeverStartsIsForgotten() async throws {
        let fakes = FakeHarnesses(FakeBehavior(rejectsResume: true))
        let (_, agent, _) = try await agentAfterTwoTurns(fakes)
        _ = agent.rewind(to: try #require(userRows(agent).last).id)
        agent.send("two again")
        await eventually({ agent.record.branch == nil && agent.record.sessionID == nil }, "branch and session are forgotten")
        #expect(agent.transcript.items.contains { if case .failure(_, let m) = $0 { m.contains("Couldn't resume") } else { false } })
    }

    @Test func aForkCopiesTheHistoryAndGoesOnFromIt() async throws {
        let fakes = FakeHarnesses()
        let (store, agent, root) = try await agentAfterTwoTurns(fakes)
        agent.setEffort("high")
        agent.setPermissionMode(.acceptEdits)

        let fork = try #require(store.fork(agent.id))
        #expect(fork.record.name == "Claude 1 (fork)")
        #expect(fork.record.workspaceID == agent.record.workspaceID && fork.record.harness == .claude)
        #expect(fork.record.model == "haiku" && fork.record.effort == "high" && fork.permissionMode == .acceptEdits)
        #expect(fork.record.branch == SessionBranch(from: SessionRef(id: "sess-1")))
        #expect(fork.record.sessionID == nil)
        #expect(fork.transcript.items == agent.transcript.items)
        #expect(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(fork.id)?.record.branch == fork.record.branch,
                "the branch persists until it starts")

        fork.send("three")
        await eventually({ fork.status == .idle && fork.record.branch == nil }, "the fork's first turn finishes")
        let start = try #require(fakes.all.last?.calls.withLock { $0.starts.first })
        #expect(start.branch == SessionBranch(from: SessionRef(id: "sess-1")))
        #expect(agent.transcript.items.count == 6, "the source is untouched")
    }

    @Test func anAgentThatNeverRanForksAsAPlainCopy() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .codex, model: "big", folder: root.appending(path: "p"))
        let fork = try #require(store.fork(agent.id))
        #expect(fork.record.branch == nil && fork.record.harness == .codex)
    }

    @Test func renamingNamesTheSessionTooWhenItRuns() async throws {
        let fakes = FakeHarnesses()
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.rename("Before it runs")
        #expect(agent.record.name == "Before it runs")
        agent.send("hi")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        agent.rename("  Parser work ")
        await eventually({ fakes.all.first?.calls.withLock { $0.actions } == [.rename("Parser work")] }, "the harness hears it")
        agent.rename("")
        #expect(AgentStore(root: root, makeHarness: fakes.make).session(agent.id)?.record.name == "Parser work")
    }

    @Test func answeringAQuestionRoutesToTheHarness() async throws {
        let question = Question(id: ApprovalID("q1"), items: [Question.Item(id: "Which?", header: "", prompt: "Which?", options: [])])
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .questionAsked(question)]
        }))
        let alerts = AlertLog()
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        store.onAlert = { alerts.kinds.append($0.kind) }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("ask me")
        await eventually({ agent.status == .awaitingApproval }, "the question is up")
        #expect(alerts.kinds == [.approval], "a question alerts like an approval")

        agent.answer(question: question.id, ["Which?": ["mine"]])
        #expect(agent.transcript.items.last == .question(QuestionCard(question: question, state: .answered(["Which?": ["mine"]]))))
        await eventually({ fakes.all.first?.calls.withLock { $0.answers[question.id] } == ["Which?": ["mine"]] }, "the answer reaches the harness")
    }

    @Test func approvingAPlanTheHarnessWaitsOnLeavesPlanModeQuietly() async throws {
        let plan = ProposedPlan(id: "p1", text: "# Plan", reply: .request)
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .planProposed(plan)]
        }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), permissionMode: .plan)
        agent.send("plan it")
        await eventually({ agent.status == .awaitingApproval }, "the plan is up")

        agent.respond(toPlan: "p1", .approve)
        #expect(agent.permissionMode == .default)
        await eventually({ fakes.all.first?.calls.withLock { $0.plans["p1"] } == .approve }, "the decision reaches the harness")
        let harness = try #require(fakes.all.first)
        harness.report(.permissionMode(.default, reason: nil))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!agent.transcript.items.contains { if case .notice = $0 { true } else { false } }, "the switch was expected")
    }

    @Test func keepingOnPlanningAfterTheTurnSendsNothing() async throws {
        let plan = ProposedPlan(id: "p1", text: "# Plan", reply: .message("Implement the plan."))
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "plan it" ? [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .planProposed(plan),
                                 .turnCompleted(TurnSummary(finalText: "")), .status(.idle)]
                              : FakeBehavior.echo(text, session)
        }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), permissionMode: .plan)
        agent.send("plan it")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "the planning turn ends")

        agent.respond(toPlan: "p1", .keepPlanning)
        #expect(fakes.all.first?.calls.withLock { $0.sends } == ["plan it"], "keeping on planning sends nothing")
        #expect(agent.permissionMode == .plan)
    }

    @Test func approvingAPlanProposedAsTheTurnEndedCarriesItOut() async throws {
        let plan = ProposedPlan(id: "p1", text: "# Plan", reply: .message("Implement the plan."))
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "plan it" ? [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .planProposed(plan),
                                 .turnCompleted(TurnSummary(finalText: "")), .status(.idle)]
                              : FakeBehavior.echo(text, session)
        }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), permissionMode: .plan)
        agent.send("plan it")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "the planning turn ends")

        agent.respond(toPlan: "p1", .approve)
        await eventually({ agent.status == .idle && fakes.all.first?.calls.withLock { $0.sends.count } == 2 }, "the plan is carried out")
        let calls = try #require(fakes.all.first).calls.withLock { $0 }
        #expect(calls.actions == [.setPermissionMode(.default)], "out of plan mode before the message")
        #expect(calls.sends == ["plan it", "Implement the plan."])
        #expect(agent.permissionMode == .default)
        #expect(userRows(agent).map(\.text) == ["plan it", "Implement the plan."])
    }

    @Test func attachmentsReachTheHarnessAndStayOnTheMessage() async throws {
        let fakes = FakeHarnesses()
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let shot = ParabolicKit.Attachment(url: root.appending(path: "shot.png"))
        agent.send("what's this?", attachments: [shot])
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        #expect(fakes.all.first?.calls.withLock { $0.attachments } == [[shot]])
        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        guard case .user(_, _, let kept)? = reopened.transcript.items.first else { Issue.record("no message"); return }
        #expect(kept == [shot])
    }

    @Test func aMessageWithFilesIsNeverRunAsACommand() async throws {
        let fakes = FakeHarnesses()
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let shot = ParabolicKit.Attachment(url: root.appending(path: "shot.png"))
        #expect(agent.submit("/compact", attachments: [shot], commands: .bundled, set: .claude) == nil)
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        #expect(fakes.all.first?.calls.withLock { $0.attachments } == [[shot]])
        #expect(userRows(agent).map(\.text) == ["/compact"])
    }

    @Test func theLatestUsageLimitsAreKeptButNotLogged() async throws {
        let windows = [RateLimitWindow(name: "five_hour", utilization: 0.5, resetsAt: nil, isLimited: false)]
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in [.rateLimits(windows)] + FakeBehavior.echo(text, session) }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ agent.latestRateLimits == windows }, "the reading is kept")
        #expect(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id)?.latestRateLimits == nil)
    }

    @Test func onlyTheHarnessesOwnModesCanBeChosen() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let codex = store.createAgent(harness: .codex, model: "big", folder: root.appending(path: "p"))
        codex.setPermissionMode(.acceptEdits)
        #expect(codex.permissionMode == .default, "Codex has no accept-edits mode")
        codex.setPermissionMode(.plan)
        #expect(codex.permissionMode == .plan)
        #expect(store.createAgent(harness: .codex, model: "big", folder: root, permissionMode: .acceptEdits).permissionMode == .default,
                "an agent started in another agent's mode takes the nearest it has")
        #expect(HarnessKind.claude.permissionModes == [.default, .acceptEdits, .plan, .auto])
        #expect(HarnessKind.codex.permissionModes.map(HarnessKind.codex.label(for:)) == ["Ask first", "Plan mode", "Approve for me"])
    }
}

@MainActor private final class AlertLog {
    var kinds: [AgentAlert.Kind] = []
}
