import Foundation
import Testing
@testable import ParabolicKit

/// Questions, plans, subagents, todos, context, and rewinding, as rows.
@Suite struct TranscriptParityTests {
    static let question = Question(id: ApprovalID("q1"), items: [
        Question.Item(id: "Which file?", header: "File", prompt: "Which file?", options: [Question.Option(label: "a.txt")]),
    ])

    @Test func aQuestionWaitsOnTheUserUntilAnswered() {
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.questionAsked(Self.question))
        #expect(t.status == .awaitingApproval && t.hasPendingApproval)
        t.apply(.status(.working))
        #expect(t.status == .awaitingApproval, "progress mid-turn doesn't hide the question")
        t.apply(.questionResolved(id: ApprovalID("q1"), answers: ["Which file?": ["a.txt"]]))
        #expect(t.items == [.question(QuestionCard(question: Self.question, state: .answered(["Which file?": ["a.txt"]])))])
        #expect(t.status == .working)
    }

    @Test func aDeclinedQuestionAndOneTheTurnOutlivedAreBothDone() {
        var declined = Transcript(replaying: [.questionAsked(Self.question), .questionResolved(id: ApprovalID("q1"), answers: nil)])
        #expect(declined.items == [.question(QuestionCard(question: Self.question, state: .expired))])
        declined.apply(.questionResolved(id: ApprovalID("q1"), answers: ["Which file?": ["a.txt"]]))
        #expect(declined.items == [.question(QuestionCard(question: Self.question, state: .expired))], "settled once")

        let lapsed = Transcript(replaying: [.questionAsked(Self.question), .turnFailed("stopped"), .status(.idle)])
        #expect(lapsed.items.first == .question(QuestionCard(question: Self.question, state: .expired)))
        #expect(lapsed.status == .idle)
    }

    @Test func aPlanTheHarnessWaitsOnHoldsTheTurnAndLapsesWithIt() {
        let plan = ProposedPlan(id: "p1", text: "# Plan", reply: .request)
        var t = Transcript(replaying: [.status(.working), .planProposed(plan)])
        #expect(t.status == .awaitingApproval)
        t.apply(.planResolved(id: "p1", decision: .approve))
        #expect(t.items == [.plan(PlanCard(plan: plan, state: .decided(.approve)))])
        #expect(t.status == .working)

        let lapsed = Transcript(replaying: [.status(.working), .planProposed(plan), .turnCompleted(TurnSummary(finalText: "")), .status(.idle)])
        #expect(lapsed.items.first == .plan(PlanCard(plan: plan, state: .expired)))
    }

    @Test func aPlanProposedAsTheTurnEndsOutlivesItUntilANewerOne() {
        let first = ProposedPlan(id: "p1", text: "# One", reply: .message("Implement the plan."))
        let second = ProposedPlan(id: "p2", text: "# Two", reply: .message("Implement the plan."))
        var t = Transcript(replaying: [.status(.working), .planProposed(first)])
        #expect(t.status == .working && !t.hasPendingApproval, "the turn goes on to its end")
        t.apply(.turnCompleted(TurnSummary(finalText: "")))
        t.apply(.status(.idle))
        #expect(t.items.first == .plan(PlanCard(plan: first)), "still waiting after the turn")
        t.apply(.planProposed(second))
        let states = t.items.compactMap { item -> PlanCard.State? in if case .plan(let card) = item { card.state } else { nil } }
        #expect(states == [.expired, .pending])
    }

    @Test func aSubagentsCallsNestAndTheirUpdatesLandOnThem() {
        let agent = ToolCall(id: "a", name: "Agent", inputJSON: "{}", summary: "look around")
        let child = ToolCall(id: "c", name: "Bash", inputJSON: "{}", summary: "ls", parentID: "a")
        let grandchild = ToolCall(id: "g", name: "Read", inputJSON: "{}", summary: "x", parentID: "c")
        let orphan = ToolCall(id: "o", name: "Bash", inputJSON: "{}", summary: "pwd", parentID: "nobody")
        var t = Transcript(replaying: [.toolStarted(agent), .toolStarted(child), .toolOutput(id: "c", chunk: "a.txt\n"),
                                       .toolStarted(grandchild), .toolFinished(id: "g", result: ToolResult(output: "1", isError: false)),
                                       .toolStarted(orphan)])
        #expect(t.items.map(\.id) == ["a", "o"], "a call whose parent is unknown is a row of its own")
        guard case .tool(let card) = t.items[0] else { Issue.record("no card"); return }
        #expect(card.children.map(\.call.id) == ["c"])
        #expect(card.children[0].output == "a.txt\n")
        #expect(card.children[0].children.map(\.result) == [ToolResult(output: "1", isError: false)])

        t.apply(.turnFailed("stopped"))
        guard case .tool(let settled) = t.items[0] else { Issue.record("no card"); return }
        #expect(settled.result?.isError == true && settled.children[0].result?.isError == true,
                "a turn that ends leaves no nested call running")
    }

    @Test func theChecklistAndContextAreTheLatestAndStartOverWithTheConversation() {
        let todos = [TodoItem(id: "1", title: "Read", status: .completed), TodoItem(id: "2", title: "Write", status: .inProgress)]
        var t = Transcript(replaying: [.todos([TodoItem(id: "1", title: "Read")]), .todos(todos),
                                       .contextUsage(ContextUsage(usedTokens: 50_000, windowTokens: 200_000))])
        #expect(t.todos == todos)
        #expect(t.contextUsage?.fraction == 0.25)
        #expect(t.items.isEmpty, "neither is a row")
        t.apply(.cleared)
        #expect(t.todos.isEmpty && t.contextUsage == nil)
    }

    @Test func rewindingDropsTheMessageAndEverythingAfterIt() {
        let call = ToolCall(id: "t", name: "Bash", inputJSON: "{}", summary: "ls")
        var t = Transcript(replaying: [
            .userMessage(id: "u1", text: "one"), .assistantMessage(id: "m1", text: "1"), .turnCompleted(TurnSummary(finalText: "1")),
            .userMessage(id: "u2", text: "two"), .toolStarted(call), .turnCompleted(TurnSummary(finalText: "2")),
            .rewound(toItem: "u2"),
        ])
        #expect(t.items.map(\.id) == ["u1", "m1", "turn-2"])
        t.apply(.toolFinished(id: "t", result: ToolResult(output: "", isError: false)))
        #expect(t.items.count == 3, "a late update to a dropped row is ignored")
        t.apply(.userMessage(id: "u3", text: "three"))
        t.apply(.assistantMessage(id: "m1", text: "1 again"))
        #expect(t.items.map(\.id) == ["u1", "m1", "turn-2", "u3"], "rows before the rewind keep their place")
        #expect(t.items[1] == .assistant(id: "m1", text: "1 again", isStreaming: false))
    }

    @Test func aMessagesAttachmentsAreOnItsRow() {
        let image = ParabolicKit.Attachment(url: URL(filePath: "/tmp/shot.PNG"))
        let notes = ParabolicKit.Attachment(url: URL(filePath: "/tmp/notes.md"))
        #expect(image.isImage && !notes.isImage)
        let t = Transcript(replaying: [.userMessage(id: "u", text: "look", attachments: [image, notes]), .userMessage(id: "v", text: "plain")])
        #expect(t.items == [.user(id: "u", text: "look", attachments: [image, notes]), .user(id: "v", text: "plain", attachments: [])])
    }

    @Test func logsFromBeforeAttachmentsAndCheckpointsStillDecode() throws {
        let decoder = JSONDecoder()
        let message = try decoder.decode(AgentEvent.self, from: Data(#"{"userMessage":{"id":"u1","text":"hi"}}"#.utf8))
        #expect(message == .userMessage(id: "u1", text: "hi"))
        let turn = try decoder.decode(AgentEvent.self, from: Data(#"{"turnCompleted":{"_0":{"finalText":"done","interrupted":false,"costUSD":0.5}}}"#.utf8))
        #expect(turn == .turnCompleted(TurnSummary(finalText: "done", costUSD: 0.5)))
        let call = try decoder.decode(AgentEvent.self, from: Data(#"{"toolStarted":{"_0":{"id":"t","name":"Bash","inputJSON":"{}","summary":"ls"}}}"#.utf8))
        #expect(call == .toolStarted(ToolCall(id: "t", name: "Bash", inputJSON: "{}", summary: "ls")))
        let record = try decoder.decode(AgentRecord.self, from: Data(#"""
            {"id":{"raw":"6F0C5A55-2E34-4B8A-9E43-55A1D7C8E2B1"},"name":"Claude 1","harness":"claude","model":"haiku",
             "workspaceID":"0B4B7C5E-6B0A-4D59-9D5E-4C1E8F2A7B10","createdAt":0,"permissionMode":"auto"}
            """#.utf8))
        #expect(record.branch == nil && record.permissionMode == .auto)
    }

    @Test func newEventsRoundTripThroughTheLog() throws {
        let events: [AgentEvent] = [
            .userMessage(id: "u", text: "look", attachments: [ParabolicKit.Attachment(url: URL(filePath: "/tmp/a.png"))]),
            .questionAsked(Self.question), .questionResolved(id: ApprovalID("q1"), answers: ["Which file?": ["a.txt"]]),
            .planProposed(ProposedPlan(id: "p", text: "# Plan", reply: .message("Implement the plan."))),
            .planResolved(id: "p", decision: .keepPlanning), .todos([TodoItem(id: "1", title: "Read")]),
            .contextUsage(ContextUsage(usedTokens: 1, windowTokens: nil)), .rewound(toItem: "u"),
            .turnCompleted(TurnSummary(finalText: "", checkpoint: "cp")),
        ]
        let log = EventLog(url: try temporaryRoot().appending(path: "log.jsonl"))
        log.append(contentsOf: events)
        #expect(log.read() == events)
    }
}
