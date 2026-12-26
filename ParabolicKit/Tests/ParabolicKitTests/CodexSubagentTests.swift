import Foundation
import Testing
@testable import ParabolicKit

/// The subagent captures are of a real `codex app-server` 0.179.0. In `subagent`, `subagent-named` and
/// `subagent-nested` gpt-5.6-luna itself answers; in the rest a scripted model does, because no prompt
/// makes a subagent fail, or ask at the right moment, every time. See SUBAGENTS in capture-codex.py.
@Suite(.timeLimit(.minutes(1))) struct CodexSubagentTests {
    private static func subagents(_ events: [AgentEvent]) -> [Subagent] {
        events.compactMap { if case .subagent(let subagent) = $0 { subagent } else { nil } }
    }

    /// Each report as "title status", with "in" the title of the subagent that started it.
    private static func reports(_ events: [AgentEvent]) -> [String] {
        let all = subagents(events)
        return all.map { one in
            let parent = one.parentID.map { id in " in \(all.first { $0.id == id }?.title ?? "nobody")" } ?? ""
            return "\(one.title) \(one.status)\(parent)"
        }
    }

    private static func cards(_ transcript: Transcript) -> [ToolCard] {
        transcript.items.compactMap { if case .tool(let card) = $0 { card } else { nil } }
    }

    /// A long task is cut to one line.
    private static let asked = "Spawn one subagent of your own (model gpt-5.6-luna, low effort) whose task is: reply with only the word pong. Wait for …"
    private static let pong = "Reply with only the word pong."

    @Test(arguments: [
        ("subagent", ["\(pong) running", "\(pong) completed"]),
        ("subagent-nested", ["\(asked) running", "\(pong) running in \(asked)", "\(pong) completed in \(asked)", "\(asked) completed"]),
        ("subagent-named", ["pong agent running", "pong agent completed"]),
        ("subagent-named-nested", ["outer running", "inner running in outer", "inner completed in outer", "outer completed"]),
        ("subagent-failed", ["reply pong running", "reply pong failed"]),
        ("subagent-stopped", ["Sleep. running", "Sleep. stopped"]),
        ("subagent-asks", ["Make a file. running", "Make a file. completed"]),
        ("subagent-asks-stopped", ["Make a file. running", "Make a file. stopped"]),
    ])
    func eachChangeOfASubagentIsReportedOnce(capture: String, expected: [String]) throws {
        let events = try CodexFixture.events("subagents/\(capture).jsonl")
        #expect(Self.reports(events) == expected)
        #expect(!events.map(label).contains { $0.hasPrefix("unknown") })
        let started = Set(events.compactMap { if case .toolStarted(let call) = $0 { call.id } else { nil } })
        let finished = Set(events.compactMap { if case .toolFinished(let id, _) = $0 { id } else { nil } })
        #expect(finished == started, "every call that ends was shown, and none is left running")
    }

    @Test func aSubagentRunsOnLunaUnderTheCardThatStartedIt() throws {
        let events = try CodexFixture.events("subagents/subagent.jsonl")
        let transcript = Transcript(replaying: events)
        #expect(transcript.subagents.map(\.model) == ["gpt-5.6-luna"])
        let card = try #require(Self.cards(transcript).first)
        #expect(Self.cards(transcript).count == 1, "waiting for it is no step of its own")
        #expect(card.call.id == transcript.subagents.first?.id)
        #expect(card.call.name == "Agent" && card.call.summary == Self.pong)
        #expect(card.call.inputJSON.contains(Self.pong), "what it was asked, in full")
        #expect(card.result == ToolResult(output: "pong", isError: false), "its answer")
    }

    @Test func aNestedSubagentHangsFromTheOneThatStartedIt() throws {
        let transcript = Transcript(replaying: try CodexFixture.events("subagents/subagent-nested.jsonl"))
        let (outer, inner) = (try #require(transcript.subagents.first), try #require(transcript.subagents.last))
        #expect(transcript.subagents.count == 2)
        #expect(outer.parentID == nil && inner.parentID == outer.id)
        #expect(transcript.subagents.allSatisfy { $0.status == .completed && $0.model == "gpt-5.6-luna" })
        let card = try #require(Self.cards(transcript).first)
        #expect(card.call.id == outer.id)
        #expect(card.children.map(\.call.id) == [inner.id])
    }

    @Test func aSubagentsWordsAndTurnsAreNotItsAgents() throws {
        let events = try CodexFixture.events("subagents/subagent-named-nested.jsonl")
        #expect(events.filter { if case .assistantMessage = $0 { true } else { false } }.count == 1)
        #expect(events.filter { $0 == .status(.working) }.count == 1)
        #expect(turnSummaries(events).count == 1)
        let context = events.compactMap { if case .contextUsage(let usage) = $0 { usage } else { nil } }
        let lines = try CodexFixture.lines("subagents/subagent-named-nested.jsonl").filter { $0.threadID != nil }
        let reports = lines.filter { $0.method == "thread/tokenUsage/updated" }.map(\.threadID)
        let main = try #require(lines.first?.threadID)
        try #require(Set(reports).count == 3, "all three threads report theirs")
        #expect(context.count == reports.filter { $0 == main }.count, "a subagent's context isn't the agent's")
    }

    @Test func aFailedSubagentSaysWhyAndItsAgentGoesOn() throws {
        let events = try CodexFixture.events("subagents/subagent-failed.jsonl")
        let card = try #require(Self.cards(Transcript(replaying: events)).first)
        #expect(card.result?.isError == true && card.result?.output.contains("The model is unavailable.") == true)
        #expect(turnSummaries(events).map(\.finalText) == ["over"])
        #expect(!events.contains { if case .turnFailed = $0 { true } else { false } })
    }

    /// Built from the captured failure: an account's limit can't be reached on demand.
    @Test func aSubagentAtTheUsageLimitDoesNotEndItsAgentsTurn() throws {
        var parser = CodexEventParser()
        let events = try CodexFixture.lines("subagents/subagent-failed.jsonl").filter { $0.threadID != nil }.flatMap { line in
            parser.parse(try #require(CodexLine(line.raw.replacing(#""codexErrorInfo":"other""#, with: #""codexErrorInfo":"usageLimitExceeded""#))))
        }
        #expect(Self.reports(events).last == "reply pong failed")
        #expect(!events.contains { if case .limitReached = $0 { true } else { false } })
    }

    @Test func aStoppedSubagentsCommandDoesNotKeepRunning() throws {
        let card = try #require(Self.cards(Transcript(replaying: try CodexFixture.events("subagents/subagent-stopped.jsonl"))).first)
        #expect(card.children.map(\.call.summary) == ["sleep 20"])
        #expect(card.children.allSatisfy { !$0.isRunning })
    }

    @Test func aSubagentsApprovalIsReportedOnceAndNamesTheAsker() throws {
        let events = try CodexFixture.events("subagents/subagent-asks.jsonl", answering: false)
        let child = try #require(Self.subagents(events).first)
        let approvals = events.compactMap { if case .approvalRequested(let approval) = $0 { approval } else { nil } }
        #expect(approvals.count == 1)
        let approval = try #require(approvals.first)
        #expect(approval.subagent == child.id)
        let parentEnd = try #require(events.firstIndex(where: isTurnEnd))
        #expect(events[..<parentEnd].contains(.approvalRequested(approval)))
        #expect(events[parentEnd...].contains(.approvalResolved(id: approval.id, decision: nil)))
        #expect(events.filter { $0 == .status(.idle) }.count == 1)
    }

    @Test func aSubagentsQuestionNamesTheAskerAndLapsesWhenTheChildStops() throws {
        var parser = CodexEventParser()
        let events = try CodexFixture.lines("subagents/subagent-asks-stopped.jsonl").filter { $0.threadID != nil }.flatMap { line in
            guard case .request(let id, "item/commandExecution/requestApproval") = line.kind else { return parser.parse(line) }
            let thread = try #require(line.threadID)
            let input = #"{"id":\#(id),"method":"item/tool/requestUserInput","params":{"threadId":"\#(thread)","turnId":"child-turn","questions":[{"id":"q","question":"Which file?"}]}}"#
            return parser.parse(try #require(CodexLine(input)))
        }
        let child = try #require(Self.subagents(events).first)
        let question = try #require(events.compactMap { if case .questionAsked(let question) = $0 { question } else { nil } }.first)
        #expect(question.subagent == child.id)
        let ended = try #require(events.firstIndex { if case .subagent(let child) = $0 { child.status == .stopped } else { false } })
        #expect(events[..<ended].contains(.questionResolved(id: question.id, answers: nil)))
    }

    @Test func aSubagentFromBeforeARelaunchCanWorkAgain() throws {
        let lines = try CodexFixture.lines("subagents/subagent-resumed.jsonl")
        let relaunch = try #require(lines.lastIndex { if case .response(.int(1)) = $0.kind { true } else { false } })
        var parser = CodexEventParser()
        let events = lines[relaunch...].filter { $0.threadID != nil }.flatMap { parser.parse($0) }
        #expect(Self.reports(events) == ["outer running", "outer completed"])
        let transcript = Transcript(replaying: events)
        #expect(Self.cards(transcript).map(\.call.id) == transcript.subagents.map(\.id))
        #expect(Self.cards(transcript).first?.result?.output == "pong again")
    }

    @Test func moreWorkForASubagentRunsTheSameOneAgain() throws {
        var parser = CodexEventParser()
        let lines = try CodexFixture.lines("subagents/subagent-resumed.jsonl")
        let work = lines.compactMap(\.item).filter { $0.givesWork && !$0.workingThreads.isEmpty }
        let thread = try #require(work.first?.workingThreads.first)
        let launch = try #require(work.first?.id)
        let followUp = try #require(work.last?.id)
        try #require(launch != followUp)
        let events = lines.filter { $0.threadID != nil }.flatMap { parser.parse($0) }
        #expect(Self.reports(events) == ["outer running", "outer completed", "outer running", "outer completed"])
        #expect(Self.subagents(events).allSatisfy { $0.id == launch && $0.thread == thread })
        let cards = Self.cards(Transcript(replaying: events))
        #expect(cards.map(\.call.id) == [launch, followUp])
        #expect(cards.map { $0.result?.output } == ["pong", "pong again"])
    }

    /// Built from the captured spawn: Codex 0.179.0 reports nothing for one it refuses outright.
    @Test(arguments: [
        #"{"type":"collabAgentToolCall","id":"c","tool":"spawnAgent","status":"failed","receiverThreadIds":[],"prompt":"Go","agentsStates":{}}"#,
        #"{"type":"collabAgentToolCall","id":"c","tool":"sendInput","status":"failed","receiverThreadIds":["x"],"prompt":"Go"}"#,
        #"{"type":"collabAgentToolCall","id":"c","tool":"spawnAgent","status":"completed"}"#,
        #"{"type":"collabAgentToolCall","id":"c"}"#,
        #"{"type":"collabAgentToolCall","id":"c","tool":"brandNew","status":"completed","receiverThreadIds":["x"]}"#,
        #"{"type":"subAgentActivity","id":"c","kind":"started","agentPath":"/root/a"}"#,
        #"{"type":"subAgentActivity","id":"c","kind":"brandNew","agentThreadId":"x","agentPath":"/root/a"}"#,
        #"{"type":"subAgentActivity","id":"c","kind":"interacted","agentThreadId":"main","agentPath":"/root"}"#,
    ])
    func anItemThatStartsNoSubagentMakesNone(item: String) throws {
        var parser = CodexEventParser()
        let line = #"{"method":"item/completed","params":{"threadId":"main","turnId":"t","item":ITEM}}"#.replacing("ITEM", with: item)
        let events = parser.parse(try #require(CodexLine(line)))
        #expect(Self.subagents(events).isEmpty)
        let failed = Self.cards(Transcript(replaying: events)).contains { $0.result?.isError == true }
        #expect(failed == item.contains("failed"), "a refused one says so on its card")
    }

    /// Whichever call is the first a process hears of, as after a relaunch.
    @Test(arguments: [
        ("item/completed", #"{"type":"collabAgentToolCall","id":"c","tool":"sendInput","status":"completed","receiverThreadIds":["x"]}"#),
        ("item/completed", #"{"type":"collabAgentToolCall","id":"c","tool":"resumeAgent","status":"completed","receiverThreadIds":["x"]}"#),
        ("item/started", #"{"type":"subAgentActivity","id":"c","kind":"started","agentThreadId":"x","agentPath":"/root/a"}"#),
        ("item/started", #"{"type":"subAgentActivity","id":"c","kind":"interacted","agentThreadId":"x","agentPath":"/root/a"}"#),
    ])
    func anItemThatGivesWorkMakesASubagent(method: String, item: String) throws {
        var parser = CodexEventParser()
        let line = #"{"method":"METHOD","params":{"threadId":"main","turnId":"t","item":ITEM}}"#
            .replacing("METHOD", with: method).replacing("ITEM", with: item)
        #expect(Self.subagents(parser.parse(try #require(CodexLine(line)))).map(\.thread) == ["x"])
    }

    // MARK: Over the wire, against the fake server

    private static func isApproval(_ event: AgentEvent) -> Bool {
        if case .approvalRequested = event { true } else { false }
    }

    @Test func aSubagentsRequestReachesOnlyItsOwnAgentAndIsAnswered() async throws {
        let fake = try FakeCodex()
        let (a, _) = try await fake.harness()
        let (b, _) = try await fake.harness()
        try await a.send(UserInput(text: "early-subagent"))
        let asked = await collect(a.events, until: isTurnEnd)
        let child = try #require(Self.subagents(asked).first)
        let approval = try #require(asked.compactMap { if case .approvalRequested(let approval) = $0 { approval } else { nil } }.first)
        #expect(approval.subagent == child.id)
        #expect(approval.summary == "touch x")
        let nestedCall = try #require(asked.compactMap { if case .toolStarted(let call) = $0, call.parentID != nil { call } else { nil } }.first)
        #expect(nestedCall.parentID == child.id)
        let started = try #require(asked.firstIndex(of: .toolStarted(nestedCall)))
        let requested = try #require(asked.firstIndex(of: .approvalRequested(approval)))
        #expect(started < requested)

        try await a.respond(to: approval.id, .allowOnce)
        let rest = await collect(a.events) { if case .subagent(let s) = $0 { s.status != .running } else { false } }
        #expect(Self.reports(rest) == ["Touch x completed"])

        try await b.send(UserInput(text: "hello"))
        #expect(Self.subagents(await collect(b.events, until: isTurnEnd)).isEmpty)
        await a.stop()
        await b.stop()
    }

    @Test func stoppingAnAgentStopsItsSubagents() async throws {
        let fake = try FakeCodex()
        let (a, _) = try await fake.harness()
        let (b, _) = try await fake.harness()
        func running() async throws -> String? {
            try await b.send(UserInput(text: "running"))
            return turnSummaries(await collect(b.events, until: isTurnEnd)).last?.finalText
        }
        try await a.send(UserInput(text: "subagent"))
        _ = await collect(a.events, until: isTurnEnd)
        #expect(try await running() == "thread-1-sub", "it outlives its agent's turn")
        await a.stop()
        #expect(try await running() == "")
        await b.stop()
    }

    @Test func stopInterruptsTheParentFirstThenTheChildOnItsOwn() async throws {
        let fake = try FakeCodex()
        let (owner, _) = try await fake.harness()
        let (observer, _) = try await fake.harness()
        func running() async throws -> String? {
            try await observer.send(UserInput(text: "running"))
            return turnSummaries(await collect(observer.events, until: isTurnEnd)).last?.finalText
        }

        try await owner.send(UserInput(text: "busy-subagent"))
        _ = await collect(owner.events, until: Self.isApproval)
        try await owner.interrupt()
        #expect(turnSummaries(await collect(owner.events, until: isTurnEnd)).last?.interrupted == true)
        #expect(try await running() == "thread-1-sub")

        try await owner.interrupt()
        #expect(try await running() == "")
        await owner.stop()
        await observer.stop()
    }

    @Test func aRequestInAThreadOfNoAgentIsRefusedNotLeftWaiting() async throws {
        let (harness, _) = try await FakeCodex().harness()
        try await harness.send(UserInput(text: "stray"))
        let heard = await collect(harness.events, until: isTurnEnd)
        #expect(turnSummaries(heard).map(\.finalText) == ["rejected"])
        #expect(!heard.contains(where: Self.isApproval))
        await harness.stop()
    }

    @Test(arguments: ["stray-count", "stray-bytes"])
    func anEvictedRequestIsRejectedBeforeTheThreadIsClaimed(scenario: String) async throws {
        let (harness, _) = try await FakeCodex().harness()
        try await harness.send(UserInput(text: scenario))
        let heard = await collect(harness.events) { Self.isApproval($0) || isTurnEnd($0) }
        #expect(turnSummaries(heard).map(\.finalText) == ["rejected"])
        #expect(!heard.contains(where: Self.isApproval))
        await harness.stop()
    }
}
