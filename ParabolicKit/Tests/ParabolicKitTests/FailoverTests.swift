import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct FailoverTests {
    /// A store whose two harnesses play their own turns, and what each was sent.
    @MainActor final class Pair {
        let claude: FakeHarnesses
        let codex: FakeHarnesses
        let root: URL
        let store: AgentStore
        var policy = FailoverPolicy.pingPong
        var alerts: [AgentAlert] = []

        init(root: URL? = nil, claude: @escaping @Sendable (String) -> [AgentEvent] = Pair.hold,
             codex: @escaping @Sendable (String) -> [AgentEvent] = Pair.hold) throws {
            let claude = FakeHarnesses(FakeBehavior(sessionID: "claude-session", turn: { text, _ in claude(text) }))
            let codex = FakeHarnesses(FakeBehavior(sessionID: "codex-session", turn: { text, _ in codex(text) }))
            self.claude = claude
            self.codex = codex
            self.root = try root ?? temporaryRoot()
            store = AgentStore(root: self.root) { $0 == .claude ? claude.make($0) : codex.make($0) }
            store.modelOptions = { kind in
                [ModelOption(id: "\(kind.rawValue)-small", displayName: ""), ModelOption(id: "\(kind.rawValue)-big", displayName: "", isDefault: true)]
            }
            store.failoverPolicy = { [unowned self] in policy }
            store.onAlert = { [unowned self] in alerts.append($0) }
        }

        func agent(_ mode: PermissionMode = .default) -> AgentSession {
            store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), permissionMode: mode)
        }

        nonisolated static let hold: @Sendable (String) -> [AgentEvent] = { _ in
            [.status(.working), .sessionStarted(SessionRef(id: "held"), model: "m")]
        }
        nonisolated static let finish: @Sendable (String) -> [AgentEvent] = { FakeBehavior.echo($0, "done") }
        nonisolated static let limit: @Sendable (String) -> [AgentEvent] = { _ in
            [.status(.working), .sessionStarted(SessionRef(id: "held"), model: "m"), .limitReached("Out of usage"), .status(.idle)]
        }
    }

    private func sends(_ harnesses: FakeHarnesses) -> [String] { harnesses.all.flatMap { $0.calls.withLock { $0.sends } } }
    private func handoffs(_ agent: AgentSession) -> [Handoff] {
        agent.transcript.items.compactMap { if case .handoff(_, let handoff) = $0 { handoff } else { nil } }
    }

    // MARK: The decision

    @Test func thePolicyPicksTheNextStep() {
        let soon = Date(timeIntervalSince1970: 100), later = Date(timeIntervalSince1970: 200)
        func step(_ policy: FailoverPolicy, moved: Bool = false, claude: Date?, codex: Date?) -> Failover.Step {
            Failover.step(policy, on: .claude, hasMoved: moved) { $0 == .claude ? claude : codex }
        }
        #expect(step(.off, claude: soon, codex: nil) == .stop)
        #expect(step(.once, claude: soon, codex: nil) == .run(.codex))
        #expect(step(.once, moved: true, claude: later, codex: nil) == .wait(until: later), "it moves once")
        #expect(step(.pingPong, moved: true, claude: later, codex: nil) == .run(.codex))
        #expect(step(.pingPong, claude: later, codex: soon) == .wait(until: soon), "the earliest reset")
        #expect(step(.pingPong, claude: nil, codex: nil) == .run(.claude), "the one with the conversation goes first")
    }

    @Test func noModeGetsLooserInAHandoff() {
        #expect(PermissionMode.allCases.map { $0.closest(in: .codex) } == [.default, .default, .plan, .auto])
        #expect(PermissionMode.allCases.map { $0.closest(in: .claude) } == PermissionMode.allCases)
    }

    // MARK: Switching

    @Test func aLimitedAgentsTaskGoesOnInTheOtherHarness() async throws {
        let pair = try Pair(claude: Pair.limit, codex: Pair.finish)
        let agent = pair.agent(.acceptEdits)
        agent.send("Build the parser")
        await eventually({ agent.status == .idle && !handoffs(agent).isEmpty }, "the other harness finishes")

        #expect(agent.record.harness == .codex)
        #expect(agent.record.model == "codex-big")
        #expect(agent.permissionMode == .default, "Codex has no accept edits")
        let handoff = try #require(handoffs(agent).first)
        #expect((handoff.from, handoff.fromModel, handoff.to) == (.claude, "haiku", .codex))
        #expect(sends(pair.codex) == [handoff.message])
        #expect(handoff.message.contains("Build the parser"))
        let start = try #require(pair.codex.all.first?.calls.withLock { $0.starts.first })
        #expect(start.resume == nil && start.branch == nil, "sessions don't cross harnesses")
        #expect(start.folder == agent.folder)
        #expect(pair.claude.all.allSatisfy { $0.calls.withLock { $0.stopped } })
        #expect(pair.alerts.map(\.kind) == [.finished], "the limit itself is no news: the task went on")

        let relaunched = try #require(AgentStore(root: pair.root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(relaunched.record.harness == .codex)
        #expect(relaunched.transcript.items == agent.transcript.items, "one transcript, with its divider")
    }

    @Test func aLimitClaudeReportsMovesTheTaskUntilItsReset() async throws {
        let events = try Fixture.claudeEvents("usage-limit.jsonl")
        let pair = try Pair(claude: { _ in events }, codex: Pair.finish)
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.status == .idle && !handoffs(agent).isEmpty }, "Codex finishes it")
        #expect(pair.store.usage.blockedUntil(.claude) == Date(timeIntervalSince1970: 4_102_444_800))
        #expect(!(handoffs(agent).first?.message.contains("hit your 5-hour limit") ?? true), "the limit is not the agent's words")
    }

    @Test func offLeavesTheTurnStopped() async throws {
        let pair = try Pair(claude: Pair.limit)
        pair.policy = .off
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.status == .idle }, "it stops")
        #expect(agent.record.harness == .claude)
        #expect(pair.codex.all.isEmpty)
        #expect(pair.alerts.map(\.kind) == [.failed])
        #expect(agent.transcript.items.contains { if case .failure(_, "Out of usage") = $0 { true } else { false } })
    }

    @Test func anyOtherFailureStaysFailed() async throws {
        let pair = try Pair(claude: { _ in [.status(.working), .turnFailed("Broken"), .status(.idle)] })
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.status == .idle }, "it stops")
        try await Task.sleep(for: .milliseconds(30))
        #expect(agent.record.harness == .claude && pair.codex.all.isEmpty)
    }

    @Test func pingPongSwitchesBackOnceTheFirstHasRoom() async throws {
        let pair = try Pair()
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.injectLimit(on: .claude, until: .now + 0.2)
        await eventually({ sends(pair.codex).count == 1 }, "Codex took over")
        try await Task.sleep(for: .milliseconds(250))
        pair.store.injectLimit(on: .codex, until: .now + 60)
        await eventually({ sends(pair.claude).count == 2 }, "and Claude again")
        #expect(handoffs(agent).map(\.to) == [.codex, .claude])
        #expect(pair.claude.all.last?.calls.withLock { $0.starts.first?.resume } == nil, "a new session")
    }

    @Test func aMessageTypedDuringTheSwitchIsInTheBrief() async throws {
        let pair = try Pair()
        pair.store.modelOptions = { kind in
            try? await Task.sleep(for: .milliseconds(60))
            return [ModelOption(id: kind.rawValue, displayName: "")]
        }
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.injectLimit(on: .claude, until: .now + 60)
        agent.send("and tidy up")
        await eventually({ sends(pair.codex).count == 1 }, "Codex took over")
        #expect(sends(pair.codex)[0].contains("and tidy up"))
        #expect(pair.claude.all.count == 1, "nothing went back to the limited harness")
    }

    @Test func aHarnessWithNoModelsIsPassedOver() async throws {
        let pair = try Pair()
        pair.store.modelOptions = { _ in [] }
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.injectLimit(on: .claude, until: .now + 0.3)
        await eventually({ agent.status == .waitingForReset }, "nobody to hand it to")
        await eventually({ sends(pair.claude).count == 2 }, "so it goes on where it was")
        #expect(agent.record.harness == .claude)
    }

    // MARK: Waiting

    @Test func bothLimitedWaitsForTheEarlierResetThenGoesOn() async throws {
        let pair = try Pair()
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.injectLimit(on: .claude, until: .now + 60)
        await eventually({ agent.record.harness == .codex && agent.record.sessionID == "held" }, "Codex works")
        let reset = Date.now + 0.4
        pair.store.injectLimit(on: .codex, until: reset)
        #expect(agent.status == .waitingForReset)
        #expect(agent.record.wait?.until == reset)
        #expect(pair.store.hasWorkingAgent, "the Mac stays awake for it")
        agent.send("also update the docs")
        #expect(sends(pair.codex).count == 1, "nothing is sent before the reset")

        await eventually({ sends(pair.codex).count == 2 }, "it goes on unprompted")
        #expect(Date.now >= reset)
        #expect(sends(pair.codex)[1].contains("has reset"))
        #expect(sends(pair.codex)[1].hasSuffix("also update the docs"))
        #expect(pair.codex.all.last?.calls.withLock { $0.starts.first?.resume?.id } == "held", "in the same session")
        #expect(agent.record.wait == nil && agent.status == .working)
        #expect(handoffs(agent).count == 1)
    }

    @Test func theWaitMovesToWhicheverResetsFirst() async throws {
        let pair = try Pair()
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        // Only now, so a slow start can't use up the wait.
        pair.store.usage.block(.codex, until: .now + 0.3)
        pair.store.injectLimit(on: .claude, until: .now + 60)
        #expect(agent.status == .waitingForReset, "Codex hasn't reset yet, so no switch")
        await eventually({ sends(pair.codex).count == 1 }, "Codex reset first")
        #expect(handoffs(agent).map(\.to) == [.codex])
    }

    @Test func onceSwitchedATaskWaitsForItsOwnReset() async throws {
        let pair = try Pair()
        pair.policy = .once
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.injectLimit(on: .claude, until: .now + 0.05)
        await eventually({ agent.record.harness == .codex && agent.record.sessionID == "held" }, "Codex works")
        try await Task.sleep(for: .milliseconds(80))
        pair.store.injectLimit(on: .codex, until: .now + 60)
        #expect(agent.status == .waitingForReset, "Claude has room, but the task moves only once")
        #expect(agent.record.harness == .codex)
    }

    @Test func aWaitSurvivesARelaunch() async throws {
        let pair = try Pair()
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.usage.block(.codex, until: .now + 60)
        pair.store.injectLimit(on: .claude, until: .now + 1.5)
        agent.send("typed while waiting")
        await agent.disconnect()

        let next = try Pair(root: pair.root)
        let again = try #require(next.store.session(agent.id))
        #expect(again.status == .waitingForReset)
        next.store.releaseInboxes()
        await eventuallyLong({ sends(next.claude).count == 1 }, "it goes on after the reset")
        #expect(sends(next.claude)[0].hasSuffix("typed while waiting"))
        #expect(next.claude.all.first?.calls.withLock { $0.starts.first?.resume?.id } == "held")
    }

    /// An agent stopped mid-turn on a turn another agent started, with both harnesses out.
    private func limitedOnAnothersTurn(_ pair: Pair, resettingIn seconds: TimeInterval) async -> AgentSession {
        let agent = pair.agent()
        agent.deliver(AgentMessage(text: "[from Claude 9]: go", hops: 1))
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.usage.block(.codex, until: .now + 60)
        pair.store.injectLimit(on: .claude, until: .now + seconds)
        return agent
    }

    @Test func aTurnAnotherAgentStartedWaitsForTheUserAfterTheReset() async throws {
        let pair = try Pair()
        let agent = await limitedOnAnothersTurn(pair, resettingIn: 0.1)
        #expect(!agent.canContinue && pair.store.hasWorkingAgent)
        await eventually({ agent.canContinue }, "it asks after the reset")
        #expect(agent.displayState() == .readyToContinue && agent.displayState().needsInput)
        #expect(!pair.store.hasWorkingAgent, "the Mac may sleep")
        #expect(sends(pair.claude).count == 1)
        await agent.disconnect()

        let next = try Pair(root: pair.root)
        let again = try #require(next.store.session(agent.id))
        next.store.releaseInboxes()
        try await Task.sleep(for: .milliseconds(50))
        #expect(again.canContinue && sends(next.claude).isEmpty, "a relaunch doesn't go on by itself either")
        again.continueTurn()
        await eventually({ sends(next.claude).count == 1 }, "the user's word does")
        #expect(sends(next.claude)[0].contains("has reset"))
        #expect(again.status == .working && again.record.wait == nil)
    }

    @Test(arguments: [true, false]) func aMessageFromTheUserLetsAnAgentsTurnGoOn(whileWaiting: Bool) async throws {
        let pair = try Pair()
        let agent = await limitedOnAnothersTurn(pair, resettingIn: 0.15)
        if !whileWaiting { await eventually({ agent.canContinue }, "it asks") }
        agent.send("go on")
        await eventually({ sends(pair.claude).count == 2 }, "it goes on")
        #expect(sends(pair.claude)[1].hasSuffix("go on"))
        #expect(agent.hops == 0)
    }

    @Test func stoppingEndsAHeldTurn() async throws {
        let pair = try Pair()
        let agent = await limitedOnAnothersTurn(pair, resettingIn: 0.05)
        await eventually({ agent.canContinue }, "it asks")
        agent.interrupt()
        #expect(agent.status == .idle && !agent.canContinue)
    }

    @Test(arguments: ["stop", "clear", "off"]) func theUserCanEndAWait(how: String) async throws {
        let pair = try Pair()
        let agent = pair.agent()
        agent.send("go")
        await eventually({ agent.record.sessionID == "held" }, "Claude works")
        pair.store.usage.block(.codex, until: .now + 60)
        pair.store.injectLimit(on: .claude, until: .now + 0.15)
        #expect(agent.status == .waitingForReset)
        switch how {
        case "stop": agent.interrupt()
        case "clear": agent.clear()
        default: pair.policy = .off
        }
        await eventually({ agent.status == .idle }, "it stops waiting")
        try await Task.sleep(for: .milliseconds(200))
        #expect(sends(pair.claude) == ["go"])
        #expect(agent.record.wait == nil && !pair.store.hasWorkingAgent)
    }

    @Test func aConversationCantRewindPastAHandoff() async throws {
        let pair = try Pair(claude: Pair.limit, codex: Pair.finish)
        let agent = pair.agent()
        agent.send("first")
        await eventually({ agent.status == .idle && !handoffs(agent).isEmpty }, "Codex finishes")
        agent.send("second")
        await eventually({ agent.status == .idle && sends(pair.codex).count == 2 }, "and again")
        let users = agent.transcript.items.compactMap { if case .user(let id, _, _) = $0 { id } else { nil } }
        #expect(agent.rewind(to: users[0]) == nil)
        #expect(agent.rewind(to: users[1]) == "second")
        #expect(agent.record.branch?.upTo != nil)
    }

    // MARK: The brief

    @Test func theBriefTellsTheWholeStoryFromTheLog() throws {
        let picture = try temporaryRoot().appending(path: "a.png")
        try Data().write(to: picture)
        let gone = Attachment(url: URL(filePath: "/nowhere/b.png"))
        var events: [AgentEvent] = [
            .userMessage(id: "0", text: "forgotten"), .fileChange(id: "f0", path: "old.txt", diff: nil), .cleared,
            .userMessage(id: "1", text: "Build it", attachments: [Attachment(url: picture), gone]),
            .fileChange(id: "f1", path: "a.txt", diff: nil), .fileChange(id: "f2", path: "b.txt", diff: nil),
            .fileChange(id: "f3", path: "a.txt", diff: nil),
            .userMessage(id: "2", text: "Use tabs"),
            .todos([TodoItem(id: "a", title: "Parse", status: .completed), TodoItem(id: "b", title: "Print", status: .inProgress)]),
        ]
        events += (1...12).map { .assistantMessage(id: "m\($0)", text: "step \($0).") }
        let brief = Handoff.brief(of: events, from: .claude)
        #expect(brief.text.contains("taking over a task from Claude"))
        #expect(brief.text.contains("## Current request\n\nBuild it\n\nUse tabs"), "too far back to be recent, still said")
        #expect(!brief.text.contains("background"), "nothing came before this request")
        #expect(brief.text.contains("Agent: step 12.") && brief.text.contains("Agent: step 3."))
        #expect(!brief.text.contains("step 2."))
        #expect(brief.text.contains("- [x] Parse\n- [~] Print"))
        #expect(brief.text.hasSuffix("## Files changed\n\n- b.txt\n- a.txt"))
        #expect(!brief.text.contains("forgotten") && !brief.text.contains("old.txt"))
        #expect(brief.attachments.map(\.url) == [picture], "a file that's gone can't be sent")
    }

    /// A real handoff redid the conversation's first, finished task and skipped the interrupted one.
    @Test func theBriefAsksForTheUnfinishedRequestOnly() throws {
        let brief = Handoff.brief(of: [
            .userMessage(id: "1", text: "Write one.txt"), .assistantMessage(id: "a", text: "Wrote one."),
            .turnCompleted(TurnSummary(finalText: "Wrote one.")),
            .userMessage(id: "2", text: "Write two.txt"), .assistantMessage(id: "b", text: "Starting two."),
            .limitReached("Out of usage"),
        ], from: .codex).text
        #expect(brief.contains("## Current request\n\nWrite two.txt\n\n## Done on it so far, oldest first\n\nAgent: Starting two."))
        #expect(brief.contains("(background, already dealt with)\n\nWrite one.txt"))
        #expect(brief.hasSuffix("## Messages before the current request (background)\n\nAgent: Wrote one."))
    }

    // MARK: What the store knows of limits

    @Test func aHarnessIsBlockedUntilEveryFullWindowResets() throws {
        let usage = UsageStore(file: try temporaryRoot().appending(path: "usage.json"))
        let now = Date(timeIntervalSince1970: 1_000)
        func window(_ name: String, _ used: Double, _ reset: TimeInterval, oneModel: Bool? = nil) -> RateLimitWindow {
            RateLimitWindow(name: name, title: name, utilization: used, resetsAt: Date(timeIntervalSince1970: reset),
                            isLimited: used >= 1, coversOneModel: oneModel)
        }
        #expect(usage.blockedUntil(.codex, now: now) == nil)
        usage.record([window("5h", 1, 2_000), window("week", 1, 3_000), window("opus", 1, 9_000, oneModel: true)], from: .codex)
        #expect(usage.blockedUntil(.codex, now: now) == Date(timeIntervalSince1970: 3_000))
        #expect(usage.blockedUntil(.codex, now: Date(timeIntervalSince1970: 3_000)) == nil)

        // The last reading was a moment before the limit.
        usage.record([window("5h", 0.97, 2_000), window("week", 0.4, 3_000)], from: .claude)
        usage.limitReached(.claude, now: now)
        #expect(usage.blockedUntil(.claude, now: now) == Date(timeIntervalSince1970: 2_000))
        usage.unblock(.claude)
        #expect(usage.blockedUntil(.claude, now: now) == nil)

        usage.limitReached(.claude, resetsAt: Date(timeIntervalSince1970: 2_500), now: now)
        #expect(usage.blockedUntil(.claude, now: now) == Date(timeIntervalSince1970: 2_500), "the harness knows best")
        usage.unblock(.claude)

        usage.record([window("week", 0.4, 3_000)], from: .claude)
        usage.limitReached(.claude, resetsAt: now, now: now)
        #expect(usage.blockedUntil(.claude, now: now) == now + Failover.retryInterval, "no window explains it, so try again later")
    }

    @Test func blocksPersistAndTheOldFileStillReads() throws {
        let file = try temporaryRoot().appending(path: "usage.json")
        let old = #"{"codex":{"readAt":"2026-12-18T00:00:00Z","windows":[{"isLimited":false,"name":"a","title":"A","utilization":0.5}]}}"#
        try Data(old.utf8).write(to: file)
        let usage = UsageStore(file: file)
        #expect(usage.readings[.codex]?.windows.map(\.title) == ["A"])
        let reset = Date(timeIntervalSince1970: 4_000_000_000)
        usage.block(.codex, until: reset)
        let again = UsageStore(file: file)
        #expect(again.blockedUntil(.codex) == reset)
        #expect(again.readings == usage.readings)
    }

    // MARK: Codex says so

    /// Shaped from codex-cli 0.179.0's generated schema (TurnError.codexErrorInfo). No real limit has been captured.
    @Test(arguments: [(#""usageLimitExceeded""#, true), (#""serverOverloaded""#, false),
                      (#"{"httpConnectionFailed":{"httpStatusCode":429}}"#, false), ("null", false)])
    func onlyCodexsUsageLimitIsALimit(info: String, isLimit: Bool) throws {
        let expected: AgentEvent = isLimit ? .limitReached("Stop") : .turnFailed("Stop")
        let error = #"{"message":"Stop","additionalDetails":null,"codexErrorInfo":\#(info)}"#
        let started = #"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","status":"inProgress"}}}"#
        let noted = #"{"method":"error","params":{"threadId":"t","turnId":"u","willRetry":false,"error":\#(error)}}"#
        func ended(_ error: String) -> String {
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","status":"failed","error":\#(error)}}}"#
        }
        for lines in [[started, ended(error)], [started, noted, ended("null")]] {
            var parser = CodexEventParser()
            #expect(lines.compactMap(CodexLine.init).flatMap { parser.parse($0) } == [.status(.working), expected, .status(.idle)])
        }
        var idle = CodexEventParser()
        #expect(try idle.parse(#require(CodexLine(noted))) == [expected])
    }
}
