import Foundation
import Testing
@testable import ParabolicKit

/// The M13 captures: plan mode, questions, branches, names, images.
@Suite struct CodexParityTests {
    @Test func aPlanArrivesWholeAsTheTurnEndsAndIsCarriedOutByAMessage() throws {
        let events = try CodexFixture.events("plan-mode.jsonl")
        let plan = try #require(events.lazy.compactMap { if case .planProposed(let p) = $0 { p } else { nil } }.first)
        #expect(plan.id == "01a28665-0f3a-78d3-afe8-6498e8a9450c")
        #expect(plan.text.hasPrefix("# Add `plan.txt`\n\n1. Create `plan.txt`"))
        #expect(plan.reply == .message("Implement the plan."))
        let labels = events.filter { !isIncidental($0) }.map(label)
        let at = try #require(labels.firstIndex { $0.hasPrefix("plan ") })
        #expect(labels[at + 1].hasPrefix("turnCompleted"), "the plan ends its turn")

        let firstTurnEnd = try #require(events.firstIndex { if case .turnCompleted = $0 { true } else { false } })
        let transcript = Transcript(replaying: events.prefix(through: firstTurnEnd + 1))
        #expect(transcript.status == .idle, "nothing holds the turn")
        guard case .plan(let card)? = transcript.items.last(where: { if case .plan = $0 { true } else { false } }) else {
            Issue.record("no plan card"); return
        }
        #expect(card.state == .pending, "it waits after its turn for the user")
    }

    @Test func aQuestionIsACardTheUserAnswers() throws {
        let events = try CodexFixture.events("ask-question.jsonl", answering: false)
        let turn = "01a28665-3b34-7ab3-809c-c2180538ba21"
        let question = try #require(events.lazy.compactMap { if case .questionAsked(let q) = $0 { q } else { nil } }.first)
        #expect(question == Question(id: ApprovalID("\(turn)-input-0"), items: [Question.Item(
            id: "greeting_filename", header: "Greeting file", prompt: "Which filename should I create for the greeting?",
            options: [Question.Option(label: "hello.txt (Recommended)", detail: "Creates the greeting file as hello.txt."),
                      Question.Option(label: "hi.txt", detail: "Creates the greeting file as hi.txt.")],
            multiSelect: false, allowsOther: true)]))
        #expect(events.map(label).contains("questionResolved \(turn)-input-0 declined"), "answered elsewhere, it lapses here")
        let answered = try CodexFixture.events("ask-question.jsonl").map(label)
        #expect(!answered.contains { $0.hasPrefix("questionResolved") }, "an answer of ours is already recorded")
    }

    @Test func tokenUsageIsHowFullTheContextIs() throws {
        let events = try CodexFixture.events("plan-mode.jsonl")
        let readings = events.compactMap { if case .contextUsage(let u) = $0 { u } else { nil } }
        #expect(readings.first == ContextUsage(usedTokens: 26654, windowTokens: 258400))
        #expect(readings.last == ContextUsage(usedTokens: 27242, windowTokens: 258400))
    }

    @Test func eachTurnEndsAtItsOwnId() throws {
        #expect(turnSummaries(try CodexFixture.events("plan-mode.jsonl")).map(\.checkpoint) == [
            "01a28665-090c-7371-80f8-ceacc5d14597", "01a28665-190f-7f01-8ebc-73dc3f232995",
        ])
    }

    @Test func aForkRemembersAllOrPartOfTheThread() throws {
        #expect(turnSummaries(try CodexFixture.events("fork.jsonl")).map(\.finalText).last == "apple banana")
        #expect(turnSummaries(try CodexFixture.events("rewind.jsonl")).map(\.finalText).last == "apple")
        #expect(turnSummaries(try CodexFixture.events("image.jsonl")).map(\.finalText) == ["Red"])
        #expect(try CodexFixture.events("name.jsonl").isEmpty, "a rename is the app's own news")
    }

    // MARK: Over the wire, against the fake server

    @Test func theClientOptsIntoTheExperimentalAPI() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        let sent = try await reply(to: "init", on: harness)
        #expect(sent["capabilities"] == ["experimentalApi": .bool(true)])
        await harness.stop()
    }

    @Test func eachTurnCarriesTheModelEffortAndMode() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness(model: "big")
        var sent = try await reply(to: "params", on: harness)
        #expect(sent["model"] == "big")
        #expect(sent["collaborationMode"] == ["mode": "default", "settings": ["model": "big", "reasoning_effort": .null,
                                                                             "developer_instructions": .null]])
        try await harness.perform(.setModel("small"))
        try await harness.perform(.setEffort("high"))
        try await harness.perform(.setPermissionMode(.plan))
        sent = try await reply(to: "params", on: harness)
        #expect(sent["model"] == "small" && sent["effort"] == "high")
        #expect(sent["collaborationMode"] == ["mode": "plan", "settings": ["model": "small", "reasoning_effort": "high",
                                                                          "developer_instructions": .null]])
        #expect(sent["approvalPolicy"] == "untrusted", "plan mode still asks first")
        await harness.stop()
    }

    @Test func anAgentOnTheDefaultModelNamesTheThreadsInItsMode() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness(mode: .plan)
        let sent = try await reply(to: "params", on: harness)
        #expect(sent["collaborationMode"]?["mode"] == "plan")
        #expect(sent["collaborationMode"]?["settings"]?["model"] == "fake-default")
        await harness.stop()
    }

    @Test func imagesGoAsLocalImagesBeforeTheTextAndFilesAfterIt() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        let input = UserInput(text: "params", attachments: [.init(url: URL(filePath: "/tmp/notes.md")), .init(url: URL(filePath: "/tmp/red.png"))])
        try await harness.send(input)
        let sent = try decoded(await collect(harness.events, until: isTurnEnd))
        #expect(sent["input"] == .array([["type": "localImage", "path": "/tmp/red.png"], ["type": "text", "text": "params\n/tmp/notes.md"]]))
        await harness.stop()
    }

    @Test(arguments: [(["file": ["b.txt"]] as QuestionAnswers?, #"{"answers":{"file":{"answers":["b.txt"]}}}"#),
                      (nil, #"{"answers":{}}"#)])
    func aQuestionIsAnsweredOnTheWire(answers: QuestionAnswers?, wire: String) async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "ask"))
        let asked = await collect(harness.events) { if case .questionAsked = $0 { true } else { false } }
        guard case .questionAsked(let question)? = asked.last else { Issue.record("no question"); return }
        #expect(question.id == ApprovalID("turn-1-input-101"))
        #expect(question.items.map(\.options.count) == [2])
        try await harness.answer(question.id, answers)
        let rest = await collect(harness.events, until: isTurnEnd).map(label)
        #expect(!rest.contains { $0.hasPrefix("questionResolved") })
        #expect(rest.last == "turnCompleted interrupted=false \(wire)")
        await harness.stop()
    }

    @Test func aBranchForksTheThreadUpToATurn() async throws {
        let fake = try FakeCodex()
        let harness = CodexHarness(server: fake.server)
        let ref = try await harness.start(AgentConfig(agentID: AgentID(), folder: URL(filePath: "/tmp"), model: "", resume: nil,
                                                      branch: SessionBranch(from: SessionRef(id: "thread-9"), upTo: "turn-3")))
        #expect(ref == SessionRef(id: "thread-1"), "a new thread")
        #expect(await collect(harness.events) { _ in true }.map(label) == ["session thread-1 fake-default"])
        let opened = try await reply(to: "opened", on: harness)
        #expect(opened["method"] == "thread/fork" && opened["threadId"] == "thread-9" && opened["lastTurnId"] == "turn-3")
        #expect(opened["approvalPolicy"] == "untrusted" && opened["sandbox"] == "workspace-write")
        await harness.stop()
    }

    @Test func aRenameNamesTheThread() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.perform(.rename("Parser work"))
        try await harness.send(UserInput(text: "name"))
        #expect(await collect(harness.events, until: isTurnEnd).map(label).last == "turnCompleted interrupted=false Parser work")
        await harness.stop()
    }

    @Test func respondingToAPlanAsksNothingOfCodex() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.respond(toPlan: "anything", .approve)
        await harness.stop()
    }

    /// Sends a turn whose final text is JSON, and decodes it.
    private func reply(to word: String, on harness: CodexHarness) async throws -> JSONValue {
        try await harness.send(UserInput(text: word))
        return try decoded(await collect(harness.events, until: isTurnEnd))
    }

    private func decoded(_ events: [AgentEvent]) throws -> JSONValue {
        let text = try #require(turnSummaries(events).last?.finalText)
        return try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}
