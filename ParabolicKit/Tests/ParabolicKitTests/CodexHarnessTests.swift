import Darwin
import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

/// A CodexAppServer whose process is Fixtures/codex/fake-app-server.py, counting launches.
final class FakeCodex: Sendable {
    final class Counter: Sendable {
        let count = Mutex(0)
    }

    private let counter = Counter()
    var launches: Int { counter.count.withLock { $0 } }
    let pids: URL
    let server: CodexAppServer

    init() throws {
        let root = try temporaryRoot()
        pids = root.appending(path: "pids")
        let script = CodexFixture.dir.appending(path: "fake-app-server.py").path
        let counter = counter
        server = CodexAppServer(ledger: ProcessLedger(file: pids)) {
            counter.count.withLock { $0 += 1 }
            return try ChildProcess.spawn(executable: "/usr/bin/python3", arguments: ["-u", script],
                                          environment: ProcessInfo.processInfo.environment, directory: root)
        }
    }

    func harness(model: String = "", resume: String? = nil, mode: PermissionMode = .default,
                 folder: String = "/tmp",
                 bridge: BridgeAccess? = nil) async throws -> (CodexHarness, SessionRef?) {
        let harness = CodexHarness(server: server)
        let ref = try await harness.start(AgentConfig(agentID: AgentID(), folder: URL(filePath: folder), model: model,
                                                      resume: resume.map(SessionRef.init(id:)), permissionMode: mode,
                                                      bridge: bridge))
        return (harness, ref)
    }
}

/// Non-delta events until `stop` matches one, or the stream ends.
func collect(_ events: AsyncStream<AgentEvent>, until stop: (AgentEvent) -> Bool) async -> [AgentEvent] {
    var seen: [AgentEvent] = []
    for await event in events where !isIncidental(event) {
        seen.append(event)
        if stop(event) { break }
    }
    return seen
}

func isTurnEnd(_ event: AgentEvent) -> Bool {
    switch event {
    case .turnCompleted, .turnFailed: true
    default: false
    }
}

@Suite(.timeLimit(.minutes(1))) struct CodexHarnessTests {
    @Test func startOpensAThreadAndReportsItsSession() async throws {
        let fake = try FakeCodex()
        let (harness, ref) = try await fake.harness(model: "big")
        #expect(ref == SessionRef(id: "thread-1"))
        let first = await collect(harness.events) { _ in true }
        #expect(first.map(label) == ["session thread-1 big"])
        await harness.stop()
    }

    @Test func agentsShareOneServerAndHearOnlyTheirOwnThread() async throws {
        let fake = try FakeCodex()
        let (a, _) = try await fake.harness()
        let (b, _) = try await fake.harness()
        try await a.send(UserInput(text: "hello"))
        try await b.send(UserInput(text: "hello"))
        let heardA = await collect(a.events, until: isTurnEnd).map(label)
        let heardB = await collect(b.events, until: isTurnEnd).map(label)
        #expect(heardA.contains("message msg-turn-1 hi from thread-1"))
        #expect(!heardA.contains { $0.contains("thread-2") })
        #expect(heardB.contains("message msg-turn-2 hi from thread-2"))
        #expect(fake.launches == 1)
        let pid = try #require(await fake.server.pid)
        #expect(try String(contentsOf: fake.pids, encoding: .utf8).hasPrefix("\(pid) "), "the server is in the ledger")
        await a.stop()
        await b.stop()
        #expect(await fake.server.pid == pid, "stopping an agent leaves the shared server up")
        kill(pid, SIGKILL)
    }

    @Test(arguments: [(ApprovalDecision.allowOnce, "accept"), (.allowForSession, "acceptForSession"), (.deny, "decline")])
    func anApprovalIsAnsweredOnTheWire(decision: ApprovalDecision, wire: String) async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "approve"))
        let asked = await collect(harness.events) { if case .approvalRequested = $0 { true } else { false } }
        guard case .approvalRequested(let approval)? = asked.last else { Issue.record("no approval"); return }
        #expect(approval == Approval(id: ApprovalID("exec-turn-1"), tool: "Shell", summary: "touch x",
                                    grant: Grant([.sameCommand], lasts: .codexSession), call: "exec-turn-1"))

        try await harness.respond(to: approval.id, decision)
        let rest = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(rest == ["toolFinished exec-turn-1 error=\(decision == .deny)", "message msg-turn-1 done:\(wire)",
                         "turnCompleted interrupted=false done:\(wire)"])
        await harness.stop()
    }

    @Test func anMCPToolsApprovalIsAnsweredAsAnElicitation() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        func ask(_ decision: ApprovalDecision) async throws -> (Approval?, String?) {
            try await harness.send(UserInput(text: "mcp"))
            let asked = await collect(harness.events) { if case .approvalRequested = $0 { true } else { isTurnEnd($0) } }
            guard case .approvalRequested(let approval)? = asked.last else { return (nil, asked.last.map(label)) }
            try await harness.respond(to: approval.id, decision)
            return (approval, await collect(harness.events, until: isTurnEnd).last.map(label))
        }
        let denied = try await ask(.deny)
        #expect(denied.0?.tool == "Spawn agent")
        #expect(denied.0?.summary == "claude: hi")
        #expect(denied.0?.detail == "harness: claude\nprompt: hi")
        #expect(denied.1 == "turnCompleted interrupted=false action:decline")
        let once = try await ask(.allowOnce)
        #expect(once.1 == "turnCompleted interrupted=false action:accept")
        #expect(once.0 != nil && once.0?.id != denied.0?.id, "each request is a card of its own")
        #expect(try await ask(.allowForSession).0 != nil, "allowing once doesn't last")
        let later = try await ask(.deny)
        #expect(later.0 == nil, "allowed for the session, it runs unasked")
        #expect(later.1 == "turnCompleted interrupted=false action:accept")
        await harness.stop()
    }

    @Test func aFormFromAnMCPServerIsRefusedNotLeftWaiting() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "form"))
        let heard = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(heard.last == "turnCompleted interrupted=false rejected")
        await harness.stop()
    }

    @Test func aThreadOpensWithTheBridgeBesideTheUsersOwnServers() async throws {
        let fake = try FakeCodex()
        let access = BridgeAccess(shim: "/app/parabolic-mcp", socket: "/s/bridge.sock", agent: AgentID(), agentName: "Codex 1")
        let (harness, _) = try await fake.harness(bridge: access)
        try await harness.send(UserInput(text: "config"))
        guard case .turnCompleted(let summary)? = await collect(harness.events, until: isTurnEnd).last else { Issue.record("no end"); return }
        let sent = try JSONDecoder().decode([JSONValue].self, from: Data(summary.finalText.utf8))
        guard case .object(let config) = sent[0] else { Issue.record("no config"); return }
        #expect(Array(config.keys) == ["mcp_servers.parabolic"], "a plain mcp_servers key would drop the user's servers")
        let server = config["mcp_servers.parabolic"]
        #expect(server?["command"] == "/app/parabolic-mcp")
        #expect(server?["env"]?["PARABOLIC_AGENT_ID"] == .string(access.agent.description))
        #expect(server?["tools"] == ["spawn_agent": ["approval_mode": "prompt"]])
        #expect(sent[1].string?.contains(access.agent.description) == true)
        await harness.stop()
    }

    /// Checked against codex-cli 0.179.0: a thread's `developerInstructions` replace the config's.
    @Test func theBridgesInstructionsFollowTheUsersOwn() async throws {
        let access = BridgeAccess(shim: "/app/parabolic-mcp", socket: "/s/bridge.sock", agent: AgentID(), agentName: "Codex 1")
        let (harness, _) = try await FakeCodex().harness(folder: "/tmp/instructed", bridge: access)
        try await harness.send(UserInput(text: "config"))
        guard case .turnCompleted(let summary)? = await collect(harness.events, until: isTurnEnd).last else { Issue.record("no end"); return }
        let sent = try JSONDecoder().decode([JSONValue].self, from: Data(summary.finalText.utf8))
        #expect(sent[1].string == "Be terse.\n\n" + access.instructions)
        await harness.stop()
    }

    @Test func aMessageMidTurnSteersAndInterruptEndsTheTurn() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "long"))
        _ = await collect(harness.events) { $0 == .status(.working) }
        try await harness.send(UserInput(text: "also this"))
        let steered = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(steered.last == "turnCompleted interrupted=false steered:also this")

        try await harness.send(UserInput(text: "long"))
        _ = await collect(harness.events) { $0 == .status(.working) }
        try await harness.interrupt()
        let interrupted = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(interrupted.last == "turnCompleted interrupted=true ")

        try await harness.send(UserInput(text: "hello"))
        let next = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(next.last == "turnCompleted interrupted=false hi from thread-1", "a send after the turn ends starts a new one")
        await harness.stop()
    }

    @Test func aSteerThatMissesTheTurnStartsANewOne() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "ghost"))
        _ = await collect(harness.events) { $0 == .status(.working) }
        try await harness.send(UserInput(text: "hello"))
        let heard = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(heard.last == "turnCompleted interrupted=false hi from thread-1")
        await harness.stop()
    }

    @Test func theModeGoesWithEachTurnSoASwitchNeedsNoRestart() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        func finalText() async throws -> String? {
            try await harness.send(UserInput(text: "policy"))
            return await collect(harness.events, until: isTurnEnd).map(label).last
        }
        #expect(try await finalText() == "turnCompleted interrupted=false untrusted/user")
        try await harness.perform(.setPermissionMode(.auto))
        // Codex ignores auto_review under `untrusted`, so the policy has to change with it.
        #expect(try await finalText() == "turnCompleted interrupted=false on-request/auto_review")
        try await harness.perform(.setPermissionMode(.default))
        #expect(try await finalText() == "turnCompleted interrupted=false untrusted/user")
        await harness.stop()
    }

    @Test func anAgentStartsInItsMode() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness(mode: .auto)
        try await harness.send(UserInput(text: "policy"))
        #expect(await collect(harness.events, until: isTurnEnd).map(label).last == "turnCompleted interrupted=false on-request/auto_review")
        await harness.stop()
    }

    @Test func compactRunsAsATurnOfItsOwn() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.perform(.compact())
        let heard = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(heard.contains("toolFinished compact-turn-1 error=false"))
        await harness.stop()
    }

    @Test func stoppingAReviewBeforeItsTurnStartsStillEndsIt() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.perform(.review(instructions: "add.py"))
        try await harness.interrupt()
        let heard = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(heard.contains("tool review-turn-1 Review add.py"))
        #expect(heard.contains { $0.hasPrefix("notice") && $0.contains("without asking") }, "Ask first doesn't cover reviews")
        #expect(heard.last == "turnCompleted interrupted=true ")
        await harness.stop()
    }

    @Test func whenTheServerDiesEveryAgentHearsWhyAndTheNextUseRespawns() async throws {
        let fake = try FakeCodex()
        let (a, _) = try await fake.harness()
        let (b, _) = try await fake.harness()
        _ = await collect(b.events) { _ in true }
        try await a.send(UserInput(text: "die"))
        for harness in [a, b] {
            let tail = await collect(harness.events) { _ in false }.map(label)
            #expect(tail.suffix(2) == ["turnFailed Codex app-server exited (status 3):\nboom", "status error"])
        }
        #expect(try String(contentsOf: fake.pids, encoding: .utf8).isEmpty, "the dead server left the ledger")

        let (c, ref) = try await fake.harness()
        #expect(ref == SessionRef(id: "thread-1"), "a fresh server")
        #expect(fake.launches == 2)
        await c.stop()
    }

    @Test func resumeReportsTheSessionOrFails() async throws {
        let fake = try FakeCodex()
        let (harness, ref) = try await fake.harness(resume: "thread-7")
        #expect(ref == SessionRef(id: "thread-7"))
        #expect(await collect(harness.events) { _ in true }.map(label) == ["session thread-7 fake-default"])
        await harness.stop()

        await #expect(throws: CodexAppServer.Failure.self) { _ = try await fake.harness(resume: "broken") }
    }

    @MainActor @Test func anAgentWhoseThreadIsGoneAnswersInANewOneAndSaysSo() async throws {
        let server = try FakeCodex().server
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: { _ in CodexHarness(server: server) })
        let agent = store.createAgent(harness: .codex, model: "big", folder: root.appending(path: "p"))
        agent.record.sessionID = "missing"
        agent.send("hello")
        await eventuallyLong({ agent.status == .idle }, "the message is answered")
        #expect(agent.transcript.items.contains { if case .assistant(_, "hi from thread-1", _) = $0 { true } else { false } })
        #expect(agent.transcript.items.contains { if case .notice(_, let text) = $0 { text.contains("no longer has") } else { false } })
        #expect(agent.record.sessionID == "thread-1")
    }

    @Test func modelsListTheDefaultFirstAndSkipHiddenOnes() async throws {
        let fake = try FakeCodex()
        #expect(try await fake.server.models().map(\.id) == ["big", "small"])
    }

    @MainActor @Test func aCodexAgentRunsThroughTheStoreLikeAnyOther() async throws {
        let fake = try FakeCodex()
        let root = try temporaryRoot()
        let server = fake.server
        let store = AgentStore(root: root, makeHarness: { _ in CodexHarness(server: server) })
        let agent = store.createAgent(harness: .codex, model: "big", folder: root.appending(path: "p"))
        agent.send("approve")
        await eventuallyLong({ agent.status == .awaitingApproval }, "the approval card is up")
        guard case .approval(let card)? = agent.transcript.items.last else { Issue.record("no card"); return }
        agent.respond(to: card.approval.id, .allowOnce)
        await eventuallyLong({ agent.status == .idle }, "the turn finishes")
        #expect(agent.record.sessionID == "thread-1")
        let rows = agent.transcript.items.map(\.id)
        #expect(rows.contains("exec-turn-1") && rows.contains("approval-exec-turn-1") && rows.contains("msg-turn-1"))
        await agent.disconnect()
    }
}

/// Like `eventually`, with room for a child process to answer.
@MainActor func eventuallyLong(_ condition: @MainActor () -> Bool, _ comment: Comment) async {
    for _ in 0..<500 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record(comment)
}
