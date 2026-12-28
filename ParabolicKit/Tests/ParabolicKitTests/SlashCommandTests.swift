import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

/// Commands typed to an agent, through the store.
@MainActor @Suite struct SlashCommandTests {
    let root: URL
    let fakes = FakeHarnesses()
    let store: AgentStore

    init() throws {
        root = try temporaryRoot()
        store = AgentStore(root: root, makeHarness: fakes.make)
    }

    private func agent(_ kind: HarnessKind = .codex) -> AgentSession {
        store.createAgent(harness: kind, model: "m", folder: root.appending(path: "p"))
    }

    @discardableResult
    private func type(_ text: String, to agent: AgentSession, set: HarnessKind = .claude) -> ComposerRequest? {
        agent.submit(text, commands: .bundled, set: set)
    }

    private func lastNotice(_ agent: AgentSession) -> String? {
        if case .notice(_, let text)? = agent.transcript.items.last { text } else { nil }
    }

    @Test func compactCallsCodexsMethodAndSendsClaudeItsOwnCommand() async throws {
        let codex = agent(.codex)
        type("/compact", to: codex)
        await eventually({ fakes.all.first?.calls.withLock { $0.actions } == [.compact()] }, "Codex compacts")
        guard case .user(_, "/compact", _)? = codex.transcript.items.first else { Issue.record("the command isn't shown"); return }

        let claude = agent(.claude)
        type("/compact keep the plan", to: claude, set: .codex)
        await eventually({ fakes.all.last?.calls.withLock { $0.sends } == ["/compact keep the plan"] }, "Claude compacts")
    }

    @Test func reviewCarriesItsInstructions() async throws {
        type("/review", to: agent())
        await eventually({ fakes.all.first?.calls.withLock { $0.actions } == [.review(instructions: nil)] }, "plain")
        type("/review the parser", to: agent())
        await eventually({ fakes.all.last?.calls.withLock { $0.actions } == [.review(instructions: "the parser")] }, "named")
    }

    @Test func initSendsCodexThePromptButShowsTheCommand() async throws {
        let codex = agent()
        type("/init", to: codex)
        await eventually({ codex.status == .idle && !fakes.all.isEmpty }, "the turn ends")
        #expect(fakes.all.first?.calls.withLock { $0.sends.first?.contains("AGENTS.md") } == true)
        guard case .user(_, "/init", _)? = codex.transcript.items.first else { Issue.record("the command isn't shown"); return }
    }

    @Test func anUnknownCommandReachesTheHarnessAsTyped() async throws {
        type("/my-skill go", to: agent(.claude))
        await eventually({ fakes.all.first?.calls.withLock { $0.sends } == ["/my-skill go"] }, "sent as is")
    }

    @Test(arguments: HarnessKind.allCases) func clearStartsANewSessionInTheSameAgentForGood(kind: HarnessKind) async throws {
        let agent = agent(kind)
        agent.send("hello")
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn")

        type("/clear", to: agent)
        #expect(agent.transcript.items.isEmpty)
        #expect(agent.record.sessionID == nil)
        #expect(try String(contentsOf: agent.log.url, encoding: .utf8).contains("echo hello"), "the old events stay on disk")
        let reopened = AgentStore(root: root, makeHarness: fakes.make).session(agent.id)
        #expect(reopened?.transcript.items.isEmpty == true, "still clear after a relaunch")

        agent.send("again")
        await eventually({ fakes.all.count == 2 && agent.status == .idle }, "next turn")
        #expect(fakes.all.first?.calls.withLock { $0.stopped } == true)
        #expect(fakes.all.last?.calls.withLock { $0.starts.map(\.resume) } == [nil])
        #expect(agent.transcript.items.count == 3)
    }

    @Test func clearMidTurnDropsTheRunningTurn() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] },
                                               lastWords: [.assistantMessage(id: "late", text: "late"), .status(.idle)]))
        let store = AgentStore(root: try temporaryRoot(), makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "m", folder: root)
        agent.send("long")
        await eventually({ fakes.all.first?.calls.withLock { $0.sends.count } == 1 }, "running")
        type("/clear", to: agent)
        #expect(agent.status == .idle)
        await eventually({ fakes.all.first?.calls.withLock { $0.stopped } == true }, "the old harness stops")
        try await Task.sleep(for: .milliseconds(30))
        #expect(agent.transcript.items.isEmpty, "its last events land nowhere")
    }

    @Test func aCommandThatNeedsATurnWaitsForTheRunningOne() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let store = AgentStore(root: try temporaryRoot(), makeHarness: fakes.make)
        let agent = store.createAgent(harness: .codex, model: "m", folder: root)
        agent.send("long")
        type("/compact", to: agent)
        #expect(lastNotice(agent)?.contains("/compact has to wait") == true)
        #expect(agent.status == .working, "the turn goes on")
        #expect(fakes.all.first?.calls.withLock { $0.actions.isEmpty } == true)
    }

    @Test func textAfterClearOpensTheNewConversation() async throws {
        let agent = agent(.claude)
        agent.send("hello")
        await eventually({ agent.record.sessionID != nil && agent.status == .idle }, "first turn")
        type("/new fix the login crash", to: agent)
        await eventually({ fakes.all.count == 2 && agent.status == .idle }, "the new conversation answers")
        #expect(fakes.all.last?.calls.withLock { $0.sends } == ["fix the login crash"])
        #expect(fakes.all.last?.calls.withLock { $0.starts.map(\.resume) } == [nil])
    }

    @Test func aMessageDuringACompactionWaitsForItAndStillAlerts() async throws {
        let gate = AsyncStream<AgentEvent>.makeStream()
        let harness = GatedHarness(gate.stream)
        let store = AgentStore(root: try temporaryRoot(), makeHarness: { _ in harness })
        var alerts: [String] = []
        store.onAlert = { alerts.append($0.body) }
        let agent = store.createAgent(harness: .codex, model: "m", folder: root)
        type("/compact", to: agent)
        await eventually({ harness.calls.withLock { $0 } == ["compact(notes: nil)"] }, "compacting")
        agent.send("then this")
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.calls.withLock { $0 } == ["compact(notes: nil)"], "held")
        gate.continuation.yield(.turnCompleted(TurnSummary(finalText: "")))
        gate.continuation.yield(.status(.idle))
        await eventually({ harness.calls.withLock { $0 } == ["compact(notes: nil)", "then this"] }, "sent once it ends")
        #expect(agent.status == .working)
        gate.continuation.yield(.turnCompleted(TurnSummary(finalText: "ok")))
        await eventually({ alerts == ["Finished", "Finished: ok"] }, "both turns alert")
    }

    @Test func modelOpensThePickerOrSwitchesToTheOneNamed() {
        let claude = agent(.claude)
        guard case .pickModel? = type("/model", to: claude) else { Issue.record("no picker"); return }
        #expect(claude.transcript.items.isEmpty)
        #expect(type("/model Sonnet", to: claude) == nil)
        #expect(claude.record.model == "sonnet")
    }

    @Test func statusHelpAndResumeAnswerWithoutStartingTheAgent() {
        let codex = agent()
        type("/status", to: codex)
        #expect(lastNotice(codex)?.contains("Codex on m") == true)
        type("/help", to: codex)
        #expect(lastNotice(codex)?.contains("/compact") == true)
        type("/resume", to: codex)
        #expect(codex.conversationSearch == "")
        codex.conversationSearch = nil
        type("/resume login crash", to: codex)
        #expect(codex.conversationSearch == "login crash")
        #expect(fakes.all.isEmpty)
        #expect(codex.status == .idle)
    }

    @Test func aCommandTheHarnessLacksIsRefusedByName() throws {
        let json = #"[{ "id": "ship", "summary": "", "aliases": { "claude": "/ship" }, "actions": { "claude": { "prompt": "Ship." } } }]"#
        let codex = agent()
        _ = codex.submit("/ship", commands: try SlashTable.bundled.merging(Data(json.utf8)), set: .claude)
        #expect(lastNotice(codex) == "/ship isn't available for Codex agents.")
        #expect(fakes.all.isEmpty)
    }

    @Test func costOnCodexAddsTheAccountsLimits() async {
        let codex = agent()
        type("/cost", to: codex)
        #expect(lastNotice(codex) == "This agent hasn't used any tokens yet.\nCodex hasn't reported this account's limits yet.")
        store.usage.record([
            RateLimitWindow(name: "a", title: "5-hour", utilization: 0.4, resetsAt: .now + 30 * 24 * 3600, isLimited: false),
            RateLimitWindow(name: "b", title: "Weekly", utilization: 0.9, resetsAt: .now - 1, isLimited: false),
        ], from: .codex)
        codex.ingest(.turnCompleted(TurnSummary(finalText: "", inputTokens: 1200, outputTokens: 30)))
        type("/usage", to: codex, set: .codex)
        let lines = lastNotice(codex)?.split(separator: "\n") ?? []
        #expect(lines.first == "Tokens: 1,200 in, 30 out over 1 turn")
        #expect(lines.dropFirst().first?.hasPrefix("5-hour limit: 40% used, resets ") == true)
        #expect(lines.last == "Weekly limit: Reset, awaiting update")
    }

    @Test func instructionsCodexCantTakeAreRefusedNotDropped() {
        let codex = agent()
        type("/compact keep the plan", to: codex)
        #expect(lastNotice(codex)?.contains("takes no instructions") == true)
        #expect(fakes.all.isEmpty)
    }
}

@MainActor @Suite struct PermissionModeTests {
    @Test func switchingModeReachesTheRunningAgentAndPersists() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "m", folder: root)
        agent.send("hello")
        await eventually({ agent.status == .idle && !fakes.all.isEmpty }, "first turn")

        agent.setPermissionMode(.auto)
        await eventually({ fakes.all.first?.calls.withLock { $0.actions } == [.setPermissionMode(.auto)] }, "switched")
        agent.send("again")
        await eventually({ agent.transcript.items.count == 6 }, "second turn")
        #expect(fakes.all.count == 1, "no restart")

        let reopened = try #require(AgentStore(root: root, makeHarness: fakes.make).session(agent.id))
        #expect(reopened.permissionMode == .auto)
        reopened.send("hi")
        await eventually({ fakes.all.count == 2 }, "relaunched")
        await eventually({ fakes.all.last?.calls.withLock { $0.starts.first?.permissionMode } == .auto }, "starts in its mode")
    }

    @Test func aRefusedSwitchGoesBackAndSaysWhy() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(performed: { _ in [.permissionMode(.default, reason: "not on this model")] }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "m", folder: root)
        agent.send("hello")
        await eventually({ agent.status == .idle && !fakes.all.isEmpty }, "first turn")
        agent.setPermissionMode(.auto)
        await eventually({ agent.permissionMode == .default }, "back to asking")
        guard case .notice(_, let text)? = agent.transcript.items.last else { Issue.record("no notice"); return }
        #expect(text.contains("Ask first") && text.contains("not on this model"))
    }

    /// Claude confirms each switch, and the first confirmation can land after the second click.
    @Test func switchingThereAndBackLeavesNoNotice() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(performed: { action in
            if case .setPermissionMode(let mode) = action { [.permissionMode(mode, reason: nil)] } else { [] }
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "m", folder: root)
        agent.send("hello")
        await eventually({ agent.status == .idle && !fakes.all.isEmpty }, "first turn")
        agent.setPermissionMode(.auto)
        agent.setPermissionMode(.default)
        await eventually({ fakes.all.first?.calls.withLock { $0.actions.count } == 2 }, "both sent")
        try await Task.sleep(for: .milliseconds(30))
        #expect(agent.permissionMode == .default)
        #expect(agent.transcript.items.count == 3, "no notice")
    }

    @Test func onlyClaudeSwitchesDuringATurn() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        for (kind, expected) in [(HarnessKind.claude, PermissionMode.auto), (.codex, .default)] {
            let agent = store.createAgent(harness: kind, model: "m", folder: root)
            agent.send("long")
            agent.setPermissionMode(.auto)
            #expect(agent.permissionMode == expected)
        }
    }

    @Test func claudeIsAlwaysToldItsMode() {
        for mode in PermissionMode.allCases {
            let args = ClaudeHarness.arguments(for: AgentConfig(agentID: AgentID(), folder: URL(filePath: "/tmp"), model: "opus",
                                                                resume: nil, permissionMode: mode))
            #expect(args.firstIndex(of: "--permission-mode").map { args[$0 + 1] } == mode.rawValue)
        }
    }

    @Test func claudeRunsUnaskedOnceInAutoMode() throws {
        let events = try Fixture.claudeEvents("auto-mode.jsonl")
        let labels = events.filter { !isIncidental($0) }.map(label)
        let switched = try #require(labels.firstIndex(of: "permissionMode auto "))
        #expect(labels[..<switched].contains { $0.hasPrefix("approval ") && $0.hasSuffix("touch asked.txt") })
        #expect(labels[switched...].contains { $0.hasPrefix("tool ") && $0.hasSuffix("touch unasked.txt") })
        #expect(!labels[switched...].contains { $0.hasPrefix("approval ") })
        #expect(!labels.contains { $0.hasPrefix("unknown") })
    }

    @Test func claudesRefusalCarriesItsReason() throws {
        let events = try Fixture.claudeEvents("auto-mode-refused.jsonl")
        #expect(events.contains(.permissionMode(.default, reason: "Cannot set permission mode to auto: auto mode unavailable for this model")))
    }

    @Test func claudesCompactionIsOneFinishedCard() throws {
        let transcript = Transcript(replaying: try Fixture.claudeEvents("compact.jsonl"))
        let cards = transcript.items.compactMap { if case .tool(let card) = $0 { card } else { nil } }
        #expect(cards.map(\.call.name) == ["Compact"])
        #expect(cards.first?.result?.isError == false)
        #expect(!transcript.items.contains { if case .unknown = $0 { true } else { false } })
        #expect(transcript.status == .idle)
    }
}

/// Records calls and says only what the test feeds it.
private final class GatedHarness: Harness {
    let kind = HarnessKind.codex
    let events: AsyncStream<AgentEvent>
    let calls = Mutex<[String]>([])

    init(_ events: AsyncStream<AgentEvent>) { self.events = events }
    func start(_ config: AgentConfig) async throws -> SessionRef? { nil }
    func send(_ input: UserInput) async throws { calls.withLock { $0.append(input.text) } }
    func refreshLimits() async {}
    func perform(_ action: HarnessAction) async throws { calls.withLock { $0.append("\(action)") } }
    func interrupt() async throws {}
    func addToTurn(_ text: String) async throws -> Bool { false }
    func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool { false }
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {}
    func answer(_ question: ApprovalID, _ answers: QuestionAnswers?) async throws {}
    func respond(toPlan id: String, _ decision: PlanDecision) async throws {}
    func stop() async {}
}
