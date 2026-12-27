import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentTreeReviewTests {
    private func session(_ kind: HarnessKind = .codex, history: [AgentEvent] = [],
                         fakes: FakeHarnesses = FakeHarnesses(FakeBehavior())) throws -> (AgentStore, AgentSession) {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        return (store, store.createAgent(harness: kind, model: kind == .claude ? "haiku" : "gpt-6.2-sol",
                                         folder: root, replaying: history))
    }

    private func user(_ id: String) -> AgentEvent { .userMessage(id: id, text: id) }

    @Test func codexRelaunchKeepsOneDotAndItsModel() throws {
        let lines = try CodexFixture.lines("subagents/subagent-resumed.jsonl")
        let split = try #require(lines.lastIndex { if case .response(.int(1)) = $0.kind { true } else { false } })
        var before = CodexEventParser(), after = CodexEventParser()
        let first = lines[..<split].filter { $0.threadID != nil }.flatMap { before.parse($0) }
        let (store, agent) = try session(history: [user("one")] + first)
        let original = try #require(store.agentTrees.first?.root.children.first)
        agent.ingest(user("two"))
        for line in lines[split...] where line.threadID != nil {
            for event in after.parse(line) { agent.ingest(event) }
        }
        let dots = try #require(store.agentTrees.first?.root.children)
        #expect(dots.map(\.id) == [original.id])
        #expect(dots.first?.model == "gpt-6.2-sol")
    }

    @Test func rewindingCodexFollowUpRestoresFirstAnswer() throws {
        let events = try CodexFixture.events("subagents/subagent-resumed.jsonl")
        let end = try #require(events.firstIndex(of: .status(.idle)))
        let history = [user("one")] + Array(events[...end]) + [user("two")] + Array(events.dropFirst(end + 1))
        let (_, agent) = try session(history: history)
        #expect(agent.rewind(to: "two") == "two")
        let answers = agent.transcript.items.compactMap { item -> String? in
            guard case .tool(let card) = item, card.call.name == "Agent" else { return nil }
            return card.result?.output
        }
        #expect(answers == ["pong"])
    }

    @Test func oldCodexLogDoesNotInventAStoppedChild() throws {
        let launch = try #require(CodexFixture.lines("subagents/subagent.jsonl").first {
            $0.method == "item/completed" && $0.item?.tool == "spawnAgent"
        })
        // Before the tree only the parent's lines were routed and this item was unknown.
        let (store, _) = try session(history: [user("one"), .unknown(type: "item/collabAgentToolCall", raw: launch.raw),
                                                .turnCompleted(TurnSummary(finalText: "pong")), .status(.idle)])
        #expect(store.agentTrees.first?.root.children.first?.statusText != "Stopped")
    }

    @Test func checkingStatusKeepsCurrentTaskVisible() throws {
        let (store, agent) = try session(.claude, history: [user("one")] + Fixture.claudeEvents("subagent.jsonl"))
        let child = try #require(store.agentTrees.first?.root.children.first)
        _ = agent.submit("/status", commands: .bundled, set: .claude)
        #expect(store.agentTrees.first?.root.children.first?.id == child.id)
    }

    @Test func rewindRestoresEarlierMembershipAndStatus() throws {
        let done = Subagent(id: "a", title: "Read", status: .completed)
        var again = done
        again.status = .running
        var failed = again
        failed.status = .failed
        let turnEnd: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "done")), .status(.idle)]
        let launch = AgentEvent.toolStarted(ToolCall(id: "a", name: "Agent", inputJSON: "{}", summary: "Read"))
        let history = [user("one"), launch, .subagent(done)] + turnEnd + [user("two")] + turnEnd
        let (_, agent) = try session(history: history + [user("three"), .subagent(again), .subagent(failed)] + turnEnd)
        #expect(agent.rewind(to: "three") == "three")
        #expect(agent.transcript.earlierSubagents == ["a"])
        #expect(agent.transcript.subagents == [done])
    }

    @Test(arguments: [Subagent.Status.completed, .failed]) func aLateEndHasARouteWhetherItsDotFoldsOrNot(ended: Subagent.Status) async throws {
        let child = Subagent(id: "a", title: "Read")
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, id in
            (text == "one" ? [.subagent(child)] : []) + FakeBehavior.echo(text, id)
        }))
        let (store, agent) = try session(.claude, fakes: fakes)
        store.toggleTree()
        agent.send("one")
        await eventually({ agent.status == .idle }, "parent finished first")
        agent.send("two")
        await eventually({ agent.status == .idle }, "another task started")
        var done = child
        done.status = ended
        try #require(fakes.all.first).report(.subagent(done))
        await eventually({ agent.transcript.subagents == [done] }, "the old child finished")
        let result = try #require(store.treePulses.last { $0.to == .agent(agent.id) })
        let layout = AgentTreeLayout(store.agentTrees)
        #expect(layout.routes(for: [result]).map(\.id) == [result.id])
        await agent.disconnect()
    }

    private func asking() throws -> [AgentEvent] {
        let events = try CodexFixture.events("subagents/subagent-asks.jsonl", answering: false)
        let resolved = try #require(events.firstIndex { if case .approvalResolved = $0 { true } else { false } })
        return Array(events[..<resolved])
    }

    @Test func parentFinishingDoesNotFailAChildCommandAwaitingPermission() throws {
        let transcript = Transcript(replaying: try asking())
        let commands = transcript.items.compactMap { if case .tool(let card) = $0 { card } else { nil } }.flatMap(\.children)
        #expect(transcript.hasPendingApproval)
        #expect(try #require(commands.first).isRunning)
    }

    @Test func childWaitingForPermissionHasAnAwaitingOutline() throws {
        let (store, agent) = try session()
        for event in try asking() { agent.ingest(event) }
        #expect(agent.status == .awaitingApproval)
        #expect(store.agentTrees.first?.root.children.first?.status == .awaiting)
    }

    @Test func oneChildRequestAlertsOnceAcrossParentTurnEnd() throws {
        let (store, agent) = try session()
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        for event in try asking() { agent.ingest(event) }
        #expect(alerts.filter { $0.kind == .approval }.count == 1)
    }

    @Test func stopWhileOnlyAChildAwaitsApprovalInterruptsIt() async throws {
        let fake = try FakeCodex()
        let (owner, _) = try await fake.harness()
        let (observer, _) = try await fake.harness()
        try await owner.send(UserInput(text: "subagent"))
        let events = await collect(owner.events, until: isTurnEnd)
        #expect(events.contains { if case .approvalRequested = $0 { true } else { false } })
        try await owner.interrupt()
        try await observer.send(UserInput(text: "running"))
        let active = turnSummaries(await collect(observer.events, until: isTurnEnd)).last?.finalText
        await owner.stop()
        await observer.stop()
        #expect(active == "")
    }

    @Test nonisolated func teardownInterruptsAChildThatStartedBeforeTheSpawnReply() async throws {
        // Replay the real order over the wire. The parser-only fixture helper bypasses inbox routing.
        let root = try temporaryRoot()
        let fixture = CodexFixture.dir.appending(path: "subagents/subagent-nested.jsonl").path
        let replay = """
        import json, sys
        lines = [json.loads(line) for line in open(sys.argv[1])]
        replies = {line["id"]: line["result"] for line in lines if "result" in line}
        interrupted = []
        for raw in sys.stdin:
            call = json.loads(raw)
            if "id" not in call: continue
            method = call.get("method")
            if method == "turn/interrupt": interrupted.append(call["params"]["turnId"])
            result = {"initialize": replies[1], "thread/start": replies[2], "turn/start": replies[3],
                      "test/interrupts": interrupted}.get(method, {})
            print(json.dumps({"id": call["id"], "result": result}))
            if method == "test/interrupts": break
            if method != "turn/start": continue
            for line in lines:
                if "method" not in line: continue
                print(json.dumps(line))
                if line["params"].get("item", {}).get("receiverThreadIds"): break
        """
        let server = CodexAppServer(ledger: ProcessLedger(file: root.appending(path: "pids"))) {
            try ChildProcess.spawn(executable: "/usr/bin/python3", arguments: ["-u", "-c", replay, fixture],
                                   environment: ProcessInfo.processInfo.environment, directory: root)
        }
        let harness = CodexHarness(server: server)
        _ = try await harness.start(AgentConfig(agentID: AgentID(), folder: root, model: "gpt-5.6-luna", resume: nil))
        try await harness.send(UserInput(text: "Start a child"))
        _ = await collect(harness.events) { if case .subagent = $0 { true } else { false } }
        await harness.stop()
        let interrupted = try await server.request("test/interrupts", JSONValue.null, as: [String].self)
        let turns = try CodexFixture.lines("subagents/subagent-nested.jsonl").filter { $0.method == "turn/started" }
        let expected = turns.prefix(2).compactMap { $0.params(TurnNotification.self)?.turn.id }
        #expect(Set(interrupted) == Set(expected))
    }

    @Test func rewindDropsAResumedClaudeChildWithNoOriginalCard() throws {
        let (store, agent) = try session(.claude, history: [user("one"), user("two")] + Fixture.claudeEvents("subagents/resumed-later.jsonl"))
        #expect(agent.rewind(to: "two") == "two")
        #expect(store.agentTrees.isEmpty)
    }

    @Test func aRunningChildStillCountsForKeepAwake() throws {
        let events = try Fixture.claudeEvents("subagent.jsonl")
        let end = try #require(events.firstIndex { if case .turnCompleted = $0 { true } else { false } })
        let idle = try #require(events[end...].firstIndex(of: .status(.idle)))
        let (store, agent) = try session(.claude)
        for event in events[...idle] { agent.ingest(event) }
        #expect(store.agentTrees.first?.root.children.first?.status == .working)
        #expect(store.hasWorkingAgent)
    }

    @Test func firstMessageAndParentAreDurableTogether() async throws {
        let root = try temporaryRoot()
        let file = root.appending(path: "workspaces.json")
        let fakes = FakeHarnesses(FakeBehavior())
        // Snapshot what a crash at first connection would leave, before delivery returns.
        let atConnect = Mutex<Data?>(nil)
        let store = AgentStore(root: root) { kind in
            atConnect.withLock { $0 = try? Data(contentsOf: file) }
            return fakes.make(kind)
        }
        let source = store.createAgent(harness: .claude, model: "haiku", folder: root)
        let target = store.createAgent(harness: .claude, model: "haiku", folder: root)
        _ = try await store.perform(.sendMessage(to: target.id.description, text: "hello"), for: source.id)
        struct Saved: Decodable { let agents: [AgentRecord] }
        let data = try #require(atConnect.withLock { $0 })
        let saved = try JSONDecoder().decode(Saved.self, from: data)
        let worker = try #require(saved.agents.first { $0.id == target.id })
        #expect(worker.lastActive != nil)
        #expect(worker.parent == source.id)
        await target.disconnect()
    }
}
