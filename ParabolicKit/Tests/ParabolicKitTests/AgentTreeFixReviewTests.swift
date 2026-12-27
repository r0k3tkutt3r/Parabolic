import Foundation
import Testing
@testable import ParabolicKit

@Suite(.timeLimit(.minutes(1))) struct AgentTreeFixReviewTests {
    private func launch(_ agent: Subagent) -> [AgentEvent] {
        [.toolStarted(ToolCall(id: agent.id, name: "Agent", inputJSON: "{}", summary: agent.title, parentID: agent.parentID)),
         .subagent(agent)]
    }

    private func card(_ id: String, in cards: [ToolCard]) -> ToolCard? {
        for candidate in cards {
            if candidate.call.id == id { return candidate }
            if let child = card(id, in: candidate.children) { return child }
        }
        return nil
    }

    private func card(_ id: String, in transcript: Transcript) -> ToolCard? {
        card(id, in: transcript.items.compactMap { if case .tool(let card) = $0 { card } else { nil } })
    }

    @Test func finishingAnOuterSubagentLeavesItsRunningDescendantsCommandOpen() throws {
        let outer = Subagent(id: "outer", title: "Outer")
        let inner = Subagent(id: "inner", parentID: outer.id, title: "Inner")
        var transcript = Transcript(replaying: launch(outer) + launch(inner))
        transcript.apply(.toolStarted(ToolCall(id: "check", name: "Shell", inputJSON: "{}", summary: "Check files", parentID: inner.id)))
        let request = Approval(id: ApprovalID("ask"), tool: "Shell", summary: "Check files", call: "check", subagent: inner.id)
        transcript.apply(.approvalRequested(request))

        var finished = outer
        finished.status = .completed
        transcript.apply(.subagent(finished))

        #expect(transcript.subagents.first { $0.id == inner.id }?.status == .running)
        #expect(transcript.pendingRequests.map(\.id) == ["approval-ask"])
        #expect(try #require(card("check", in: transcript)).isRunning)
    }

    @Test @MainActor func rewindRemovesTheLaterSubagentsCardFromTheEarlierLaunchCard() throws {
        let outer = Subagent(id: "outer", title: "Outer")
        let inner = Subagent(id: "inner", parentID: outer.id, title: "Inner")
        let end: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "done")), .status(.idle)]
        let first = [AgentEvent.userMessage(id: "one", text: "First"), .status(.working)] + launch(outer) + end
        let second = [AgentEvent.userMessage(id: "two", text: "Second"), .status(.working)] + launch(inner) + end
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(FakeBehavior()).make)
        let agent = store.createAgent(harness: .codex, model: "small", folder: root, replaying: first + second)
        try #require(card(inner.id, in: agent.transcript) != nil)

        try #require(agent.rewind(to: "two") == "Second")

        #expect(agent.transcript.subagents.map(\.id) == [outer.id])
        #expect(card(inner.id, in: agent.transcript) == nil)
    }

    @Test func rewindKeepsWhatTheSubagentDidBeforeTheCut() throws {
        let outer = Subagent(id: "outer", title: "Outer")
        func call(_ id: String) -> AgentEvent {
            .toolStarted(ToolCall(id: id, name: "Shell", inputJSON: "{}", summary: id, parentID: outer.id))
        }
        var transcript = Transcript(replaying: [.userMessage(id: "one", text: "First"), .status(.working)] + launch(outer)
            + [call("before"), .status(.idle), .userMessage(id: "two", text: "Second"), call("after")])
        try #require(card("after", in: transcript) != nil)

        transcript.apply(.rewound(toItem: "two"))

        #expect(card("before", in: transcript) != nil)
        #expect(card("after", in: transcript) == nil)
    }

    @Test @MainActor func aSubagentAtWorkCanBeStoppedAfterItsAgentsTurn() throws {
        let running = Subagent(id: "running", title: "Running")
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(FakeBehavior()).make)
        let agent = store.createAgent(harness: .claude, model: "small", folder: root, replaying: [])
        #expect(!agent.canStop)
        for event in launch(running) + [.turnCompleted(TurnSummary(finalText: "started it")), .status(.idle)] { agent.ingest(event) }
        #expect(!agent.status.isMidTurn)
        #expect(agent.canStop)
        var ended = running
        ended.status = .completed
        agent.ingest(.subagent(ended))
        #expect(!agent.canStop)
    }

    @Test @MainActor func aRewoundResultDoesNotPulseFromAnUnrelatedFold() throws {
        let earlier = Subagent(id: "earlier", title: "Earlier", status: .completed)
        let recent = Subagent(id: "recent", title: "Recent", status: .completed)
        let end: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "done")), .status(.idle)]
        let first = [AgentEvent.userMessage(id: "one", text: "First"), .status(.working)] + launch(earlier) + end
        let second = [AgentEvent.userMessage(id: "two", text: "Second"), .status(.working)] + end
        let third = [AgentEvent.userMessage(id: "three", text: "Third"), .status(.working)] + launch(recent) + end
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(FakeBehavior()).make)
        let agent = store.createAgent(harness: .codex, model: "small", folder: root, replaying: first + second + third)
        let from = AgentTreeNode.ID.subagent(owner: agent.id, call: recent.id)
        store.pulse(from: from, to: .agent(agent.id))
        try #require(AgentTreeLayout(store.agentTrees).routes(for: store.treePulses).first?.from.id == from)

        try #require(agent.rewind(to: "three") == "Third")

        let layout = AgentTreeLayout(store.agentTrees)
        try #require(layout.dots.contains { $0.id == .earlier(owner: agent.id, parent: nil) })
        #expect(layout.routes(for: store.treePulses).isEmpty)
    }

    private func scriptedCodex(_ script: String, arguments: [String] = []) async throws -> (CodexHarness, CodexAppServer) {
        let root = try temporaryRoot()
        let server = CodexAppServer(ledger: ProcessLedger(file: root.appending(path: "pids"))) {
            try ChildProcess.spawn(executable: "/usr/bin/python3", arguments: ["-u", "-c", script] + arguments,
                                   environment: ProcessInfo.processInfo.environment, directory: root)
        }
        let harness = CodexHarness(server: server)
        _ = try await harness.start(AgentConfig(agentID: AgentID(), folder: root, model: "small", resume: nil))
        return (harness, server)
    }

    @Test func anEarlyChildAnswerSurvivesTheLaunchCompletion() async throws {
        let fixture = CodexFixture.dir.appending(path: "subagents/subagent-named.jsonl")
        let script = """
        import json, sys
        lines = [json.loads(line) for line in open(sys.argv[1])]
        replies = {line["id"]: line["result"] for line in lines if "result" in line}
        for raw in sys.stdin:
            call = json.loads(raw)
            method = call.get("method")
            if "id" not in call: continue
            result = {"initialize": replies[1], "thread/start": replies[2], "turn/start": replies[3]}.get(method, {})
            print(json.dumps({"id": call["id"], "result": result}))
            if method == "test/done": break
            if method != "turn/start": continue
            launch, launch_end = [line for line in lines if line.get("params", {}).get("item", {}).get("kind") == "started"]
            child = launch["params"]["item"]["agentThreadId"]
            for line in lines:
                if "method" not in line or line == launch or line["params"].get("threadId") == child: continue
                if line == launch_end:
                    for early in lines:
                        if early.get("params", {}).get("threadId") == child: print(json.dumps(early))
                    print(json.dumps(launch))
                print(json.dumps(line))
        """
        let (harness, server) = try await scriptedCodex(script, arguments: [fixture.path])
        try await harness.send(UserInput(text: "Start a fast child"))
        let events = await collect(harness.events, until: isTurnEnd)
        await harness.stop()
        _ = try await server.request("test/done", JSONValue.null, as: Empty.self)

        let transcript = Transcript(replaying: events)
        let child = try #require(transcript.subagents.first)
        #expect(child.status == .completed)
        #expect(try #require(card(child.id, in: transcript)).result?.output == "pong")
    }

    /// The launch is read as its starter's, and the answer as the subagent's own.
    @Test func aNestedSubagentsEarlyAnswerSurvivesToo() throws {
        func line(_ method: String, _ thread: String, _ rest: String) throws -> CodexLine {
            try #require(CodexLine(#"{"method":"\#(method)","params":{"threadId":"\#(thread)",\#(rest)}}"#))
        }
        func launch(_ id: String, of thread: String) -> String {
            #""item":{"type":"subAgentActivity","id":"\#(id)","kind":"started","agentThreadId":"\#(thread)","agentPath":"/\#(thread)"}"#
        }
        var parser = CodexEventParser()
        let transcript = Transcript(replaying: try [
            line("turn/started", "main", #""turn":{"id":"1","status":"inProgress"}"#),
            line("item/started", "main", launch("outer", of: "child")),
            line("turn/started", "child", #""turn":{"id":"2","status":"inProgress"}"#),
            line("item/started", "child", launch("inner", of: "grandchild")),
            line("turn/started", "grandchild", #""turn":{"id":"3","status":"inProgress"}"#),
            line("item/completed", "grandchild", #""item":{"type":"agentMessage","id":"m","text":"pong"}"#),
            line("turn/completed", "grandchild", #""turn":{"id":"3","status":"completed"}"#),
            line("item/completed", "child", launch("inner", of: "grandchild")),
        ].flatMap { parser.parse($0) })

        #expect(transcript.subagents.map(\.status) == [.running, .completed])
        #expect(try #require(card("inner", in: transcript)).result?.output == "pong")
    }

    @Test func stopInterruptsAChildAwaitingApprovalAfterItsStartWasEvicted() async throws {
        let script = """
        import json, sys
        interrupted = []
        def emit(**line): print(json.dumps(line))
        def note(method, **params): emit(method=method, params=params)
        for raw in sys.stdin:
            call = json.loads(raw)
            method = call.get("method")
            if "id" not in call: continue
            if method == "turn/interrupt": interrupted.append(call["params"]["turnId"])
            result = {"thread/start": {"thread": {"id": "main"}}, "turn/start": {"turn": {"id": "main-turn"}},
                      "test/interrupts": interrupted}.get(method, {})
            emit(id=call["id"], result=result)
            if method == "test/done": break
            if method != "turn/start": continue
            note("turn/started", threadId="main", turn={"id": "main-turn", "status": "inProgress"})
            note("turn/started", threadId="child", turn={"id": "child-turn", "status": "inProgress"})
            for _ in range(256): note("thread/status/changed", threadId="unclaimed")
            emit(id=999, method="item/commandExecution/requestApproval",
                 params={"threadId": "child", "turnId": "child-turn", "itemId": "shell", "command": "touch x"})
            note("item/completed", threadId="main", turnId="main-turn",
                 item={"type": "collabAgentToolCall", "id": "spawn", "tool": "spawnAgent", "status": "completed",
                       "receiverThreadIds": ["child"]})
            note("turn/completed", threadId="main", turn={"id": "main-turn", "status": "completed"})
        """
        let (harness, server) = try await scriptedCodex(script)
        try await harness.send(UserInput(text: "Start a child"))
        let events = await collect(harness.events, until: isTurnEnd)
        let transcript = Transcript(replaying: events)
        #expect(transcript.status == .awaitingApproval)
        #expect(transcript.pendingRequests.count == 1)
        try await harness.interrupt()
        let interrupted = try await server.request("test/interrupts", JSONValue.null, as: [String].self)
        await harness.stop()
        _ = try await server.request("test/done", JSONValue.null, as: Empty.self)

        #expect(interrupted == ["child-turn"])
    }
}
