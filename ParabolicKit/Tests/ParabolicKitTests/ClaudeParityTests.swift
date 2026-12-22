import Foundation
import Testing
@testable import ParabolicKit

/// The M13 captures: questions, plans, subagents, todos, mid-session control, attachments, branches.
@Suite struct ClaudeParityTests {
    @Test func aQuestionIsACardNotAToolCall() throws {
        let events = try Fixture.claudeEvents("ask-question.jsonl")
        let labels = events.filter { !isIncidental($0) }.map(label)
        #expect(labels.prefix(3) == [
            "status working",
            "session aec36271-a37e-4918-b850-d54e36cecba2 claude-haiku-5-5",
            "question 354f05eb-d225-4dba-b78b-67e231fc612f Which greeting file should I create? [hello.txt|hi.txt]",
        ])
        #expect(!labels.contains { $0.contains("toolu_01XRFa3S1uHTRXK9c8ubsTnW") }, "neither a card nor a result for the call")
        #expect(labels.contains("tool toolu_01TsqubovSK89uxaqvuoTpjh Write hello.txt"), "the turn carries on")
        let question = try #require(events.lazy.compactMap { if case .questionAsked(let q) = $0 { q } else { nil } }.first)
        #expect(question.items.first == Question.Item(
            id: "Which greeting file should I create?", header: "Greeting file", prompt: "Which greeting file should I create?",
            options: [Question.Option(label: "hello.txt", detail: "Create hello.txt containing the word hi"),
                      Question.Option(label: "hi.txt", detail: "Create hi.txt containing the word hi")],
            multiSelect: false, allowsOther: true))
    }

    @Test func aPlanIsACardAndApprovingItLeavesPlanMode() throws {
        let events = try Fixture.claudeEvents("plan-approve.jsonl")
        let labels = events.filter { !isIncidental($0) }.map(label)
        let plan = "plan 4c239f61-cb1a-43ce-b7ff-e69756fe6f2a request"
        let at = try #require(labels.firstIndex(of: plan))
        #expect(labels[at + 1] == "permissionMode default ", "the CLI reports leaving plan mode once approved")
        #expect(!labels.contains { $0.contains("toolu_01VCJrep7Vr8WXAdkdUHUPve") })
        let proposed = try #require(events.lazy.compactMap { if case .planProposed(let p) = $0 { p } else { nil } }.first)
        #expect(proposed.text.hasPrefix("# Plan: create plan.txt\n"))
        #expect(labels.contains("tool toolu_01VZ1CBKhvyz43tNmNyMQXX1 Write plan.txt"), "then it implements the plan")
    }

    @Test func eachPlanTheModelProposesAgainIsACardOfItsOwn() throws {
        let transcript = Transcript(replaying: try Fixture.claudeEvents("plan-keep-planning.jsonl"))
        let plans = transcript.items.compactMap { if case .plan(let card) = $0 { card } else { nil } }
        #expect(plans.map(\.plan.id) == ["ed646663-7530-46f0-bcf9-2c17e2fd2695", "494ad119-029b-473b-aeb2-eee0146fbf3b",
                                         "a3c0be65-fe68-41f6-8bbc-eaf7c6c6428e", "33d2a931-6de2-44ca-b4d2-d99f111cd43c"])
        #expect(plans.allSatisfy { $0.state == .expired }, "a newer plan or the turn's end leaves none waiting")
        #expect(transcript.items.contains { if case .question = $0 { true } else { false } })
        #expect(transcript.status == .idle)
    }

    @Test func aSubagentsCallsNestUnderTheCallThatStartedIt() throws {
        let events = try Fixture.claudeEvents("subagent.jsonl")
        let agent = "toolu_01LYwZwXVhKSpNtd4fiKZzAa", bash = "toolu_01RbrVFHXuD3ErDudKy1ABos"
        let labels = events.filter { !isIncidental($0) }.map(label)
        #expect(labels.contains("tool \(bash) Bash ls in \(agent)"))
        #expect(labels.contains("toolFinished \(bash) error=false"))
        #expect(!labels.contains { $0.hasPrefix("message") && $0.contains("produced no output") }, "the subagent's words stay inside it")

        let transcript = Transcript(replaying: events)
        let card = try #require(transcript.items.lazy.compactMap { if case .tool(let c) = $0, c.call.id == agent { c } else { nil } }.first)
        #expect(card.children.map(\.call.id) == [bash])
        #expect(card.children.first?.result == ToolResult(output: "(Bash completed with no output)", isError: false),
                "a result after the turn's end still lands on the call")
        #expect(!transcript.items.contains { $0.id == bash }, "no row of its own")
    }

    @Test func theTaskToolsKeepOneChecklist() throws {
        let events = try Fixture.claudeEvents("todos.jsonl")
        #expect(events.compactMap { if case .todos = $0 { label($0) } else { nil } } == [
            "todos 1:Say hi:pending",
            "todos 1:Say hi:pending, 2:Say bye:pending",
            "todos 1:Say hi:completed, 2:Say bye:pending",
            "todos 1:Say hi:completed, 2:Say bye:completed",
        ])
        #expect(Transcript(replaying: events).todos.map(\.status) == [.completed, .completed])
    }

    /// Synthetic: no capture uses TodoWrite, the other model family's list.
    @Test func todoWriteReplacesTheListAndADeletedTaskLeavesIt() {
        var todos = ClaudeTodos()
        let list = JSONValue.object(["todos": .array([
            ["content": "Read", "status": "completed", "activeForm": "Reading"],
            ["content": "Write", "status": "in_progress", "activeForm": "Writing"],
        ])])
        todos.started("w", name: "TodoWrite", input: list)
        #expect(todos.finished("w", output: "ok", failed: false)?.map(\.status) == [.completed, .inProgress])
        todos.started("u", name: "TaskUpdate", input: ["taskId": "1", "status": "deleted"])
        #expect(todos.finished("u", output: "Updated task #1 deleted", failed: false)?.map(\.title) == ["Write"])
        todos.started("x", name: "TaskUpdate", input: ["taskId": "2", "subject": "Write it all"])
        #expect(todos.finished("x", output: "denied", failed: true) == nil, "a failed call changes nothing")
    }

    @Test func midSessionControlsAnswerWithoutOpeningATurn() throws {
        let events = try Fixture.claudeEvents("mid-session.jsonl")
        let labels = events.filter { !isIncidental($0) }.map(label)
        #expect(labels == [
            "status working",
            "session eb5ffe6a-154f-4e8d-a1f5-c685b2d6d621 claude-haiku-5-5",
            "message msg_011Ci8Bro5GRSskjgBmsuLCD:0 one",
            "turnCompleted interrupted=false one",
            "status idle",
            "permissionMode acceptEdits ",
            "status working",
            "message msg_011Ci8BrtddVcyBw4FY1LPn8:0 Sonnet 5.5",
            "turnCompleted interrupted=false Sonnet 5.5",
            "status idle",
        ], "the model switch's echo and the rename are not a turn")
    }

    /// The captured answer to a usage request, under the id Parabolic gives its own.
    @Test func theUsageAnswerListsTheAccountsWindows() throws {
        let line = try #require(Fixture.lines("usage-limits.jsonl").first { $0.contains(#""request_id":"ctl-1""#) })
        var parser = ClaudeEventParser()
        let events = parser.parse(line: line.replacing(#""request_id":"ctl-1""#, with: #""request_id":"use-1""#))
        #expect(events == [.rateLimits([
            RateLimitWindow(name: "five_hour", title: "5-hour", utilization: 0.13, resetsAt: Date(timeIntervalSince1970: 1_797_655_200), isLimited: false),
            RateLimitWindow(name: "seven_day", title: "Weekly", utilization: 0.48, resetsAt: Date(timeIntervalSince1970: 1_797_840_000), isLimited: false),
        ])])
        #expect(events.allSatisfy { !$0.isPersisted })
    }

    @Test func aLimitOfOneModelIsNamedAfterIt() {
        var parser = ClaudeEventParser()
        let events = parser.parse(line: #"""
            {"type":"control_response","response":{"subtype":"success","request_id":"use-1","response":{"rate_limits":{
            "seven_day_opus":{"utilization":100,"resets_at":"2026-12-21T08:00:00.5+00:00"},"seven_day_sonnet":null,
            "seven_day_breakdown":{"rows":[]},"extra_usage":{"utilization":3}}}}}
            """#)
        #expect(events == [.rateLimits([RateLimitWindow(name: "seven_day_opus", title: "Weekly Opus", utilization: 1,
                                                        resetsAt: Date(timeIntervalSince1970: 1_797_840_000.5), isLimited: true, coversOneModel: true)])])
    }

    /// Rows as the Agent SDK documents them; the `model_scoped` ones are guesses, since none was ever seen.
    @Test func limitsListedPerModelShowOnceEach() {
        let line = #"""
            {"type":"control_response","response":{"subtype":"success","request_id":"use-1","response":{"rate_limits":{
            "five_hour":{"utilization":10,"resets_at":null},
            "limits":[{"kind":"session","percent":10},{"kind":"weekly_scoped","percent":64,"resets_at":"2026-12-21T08:00:00+00:00","scope":{"model":{"display_name":"Opus"}}},
                      {"kind":"weekly_scoped","percent":5,"scope":{"surface":{"display_name":"Cowork"}}}],
            "model_scoped":[{"display_name":"Opus","utilization":64},{"model":"Sonnet","utilization":7},{"odd":1},3]}}}}
            """#
        #expect(ClaudeLimits.parse(line) == [
            RateLimitWindow(name: "five_hour", title: "5-hour", utilization: 0.1, resetsAt: nil, isLimited: false),
            RateLimitWindow(name: "weekly_scoped/Opus", title: "Weekly Opus", utilization: 0.64,
                            resetsAt: Date(timeIntervalSince1970: 1_797_840_000), isLimited: false, coversOneModel: true),
            RateLimitWindow(name: "weekly_scoped/Sonnet", title: "Weekly Sonnet", utilization: 0.07, resetsAt: nil, isLimited: false, coversOneModel: true),
        ])
    }

    /// The captured answer to a context request, under the id Parabolic gives its own.
    @Test func theContextReadingAfterATurnBecomesUsage() throws {
        let line = try #require(Fixture.lines("mid-session.jsonl").first { $0.contains(#""request_id":"ctl-4""#) })
        var parser = ClaudeEventParser()
        let events = parser.parse(line: line.replacing(#""request_id":"ctl-4""#, with: #""request_id":"ctx-1""#))
        #expect(events == [.contextUsage(ContextUsage(usedTokens: 20796, windowTokens: 1_000_000))])
        #expect(parser.parse(line: line).isEmpty, "an answer to some other request is not a reading")
    }

    @Test func eachTurnEndsAtACheckpointABranchCanStopAt() throws {
        let events = try Fixture.claudeEvents("branch-source.jsonl")
        #expect(turnSummaries(events).map(\.checkpoint) == ["37cc10be-a0c5-404b-870a-751487326e2e",
                                                             "05e7552e-0899-4d69-99bf-366f566b054b"])
        let midSession = try Fixture.claudeEvents("mid-session.jsonl")
        #expect(turnSummaries(midSession).first?.checkpoint == "34084fcf-677e-43ff-9b95-630754ea9ba6",
                "the CLI's echo of a local command is not part of the turn")
    }

    /// What the CLI said to a message with an image, then to one naming a file.
    @Test func attachedImagesAndNamedFilesReachTheModel() throws {
        #expect(turnSummaries(try Fixture.claudeEvents("attachments.jsonl")).map(\.finalText) == ["Red", "pelican"])
    }

    @Test func aBranchStartsANewSessionWithAllOrPartOfTheHistory() throws {
        let fork = try Fixture.claudeEvents("fork.jsonl"), rewind = try Fixture.claudeEvents("rewind.jsonl")
        #expect(fork.map(label).contains("session 5f29660c-c23f-4973-b703-609a2d11c9ae claude-haiku-5-5"), "reported as the new session")
        #expect(turnSummaries(fork).map(\.finalText) == ["apple, banana"])
        #expect(turnSummaries(rewind).map(\.finalText) == ["apple"])
    }

    @Test func everyCaptureParsesWithoutUnknownEvents() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: Fixture.claudeDir.path).filter { $0.hasSuffix(".jsonl") }
        #expect(names.count == 29)
        for name in names {
            let unknown = try Fixture.claudeEvents(name).filter { if case .unknown = $0 { true } else { false } }
            #expect(unknown.isEmpty, "\(name): \(unknown.map(label))")
        }
    }

    // MARK: Answering

    @Test func answersGoBackInTheToolsInputKeyedByQuestion() throws {
        var control = try Self.control(after: "ask-question.jsonl", keeping: "354f05eb-d225-4dba-b78b-67e231fc612f")
        let reply = control.answer(question: ApprovalID("354f05eb-d225-4dba-b78b-67e231fc612f"),
                                   ["Which greeting file should I create?": ["hello.txt", "hi.txt"]])
        #expect(reply?["response"]?["response"]?["behavior"] == "allow")
        let input = try #require(reply?["response"]?["response"]?["updatedInput"])
        #expect(input["answers"] == ["Which greeting file should I create?": "hello.txt, hi.txt"])
        #expect(input["questions"] != nil, "the questions go back as asked")
        #expect(control.answer(question: ApprovalID("354f05eb-d225-4dba-b78b-67e231fc612f"), [:]) == nil, "answered once")
    }

    @Test func notAnsweringDeclinesTheQuestion() throws {
        var control = try Self.control(after: "ask-question.jsonl", keeping: "354f05eb-d225-4dba-b78b-67e231fc612f")
        let reply = control.answer(question: ApprovalID("354f05eb-d225-4dba-b78b-67e231fc612f"), nil)
        #expect(reply?["response"]?["response"] == ["behavior": "deny", "message": "The user chose not to answer."])
    }

    @Test func approvingAPlanAllowsItAndLeavesPlanMode() throws {
        let id = "4c239f61-cb1a-43ce-b7ff-e69756fe6f2a"
        var control = try Self.control(after: "plan-approve.jsonl", keeping: id)
        let body = control.respond(toPlan: id, .approve)?["response"]?["response"]
        #expect(body?["behavior"] == "allow")
        #expect(body?["updatedInput"]?["plan"]?.string?.hasPrefix("# Plan: create plan.txt") == true)
        #expect(body?["updatedPermissions"] == .array([["type": "setMode", "mode": "default", "destination": "session"]]))
    }

    @Test func keepingOnPlanningTellsTheModelToWait() throws {
        let id = "4c239f61-cb1a-43ce-b7ff-e69756fe6f2a"
        var control = try Self.control(after: "plan-approve.jsonl", keeping: id)
        #expect(control.respond(toPlan: id, .keepPlanning)?["response"]?["response"] == [
            "behavior": "deny", "message": "The user wants to keep planning. Stop now and wait for their feedback on the plan.",
        ])
    }

    @Test func eachTurnsEndAsksForTheMeters() throws {
        var control = ClaudeControl()
        let result = try #require(ClaudeLine(json: #"{"type":"result","subtype":"success","is_error":false,"result":"ok"}"#))
        #expect(control.receive(result) == [
            ["type": "control_request", "request_id": "ctx-1", "request": ["subtype": "get_context_usage", "detail": "summary"]],
            ["type": "control_request", "request_id": "use-2", "request": ["subtype": "get_usage", "skip_behaviors": .bool(true)]],
        ])
        #expect(control.receive(result).map { $0["request_id"] } == ["ctx-3", "use-4"], "new ids each time")
    }

    @Test func aLimitMovingMidTurnAsksForTheFigures() throws {
        let event = try #require(Fixture.lines("mid-session.jsonl").first { $0.contains("rate_limit_event") })
        var control = ClaudeControl()
        #expect(control.receive(try #require(ClaudeLine(json: event))).map { $0["request"]?["subtype"] } == ["get_usage"])
    }

    @Test(arguments: [
        (HarnessAction.setModel("sonnet"), #"{"model":"sonnet","subtype":"set_model"}"#),
        (.setEffort("low"), #"{"settings":{"effortLevel":"low"},"subtype":"apply_flag_settings"}"#),
        (.setEffort(nil), #"{"settings":{"effortLevel":null},"subtype":"apply_flag_settings"}"#),
        (.rename("Parser work"), #"{"source":"host","subtype":"rename_session","title":"Parser work"}"#),
        (.setPermissionMode(.plan), #"{"mode":"plan","subtype":"set_permission_mode"}"#),
    ])
    func midSessionChangesAreControlRequests(action: HarnessAction, request: String) {
        #expect(ClaudeHarness.controlRequest(for: action)?.1.compactText == request)
    }

    // MARK: Launching

    @Test func aBranchResumesACopyOfTheSession() {
        func arguments(_ branch: SessionBranch?, resume: String? = nil) -> String {
            ClaudeHarness.arguments(for: AgentConfig(agentID: AgentID(), folder: URL(filePath: "/tmp"), model: "haiku",
                                                     resume: resume.map(SessionRef.init(id:)), branch: branch))
                .joined(separator: " ")
        }
        #expect(arguments(SessionBranch(from: SessionRef(id: "s1"))).contains("--resume s1 --fork-session"))
        #expect(!arguments(SessionBranch(from: SessionRef(id: "s1"))).contains("--resume-session-at"))
        #expect(arguments(SessionBranch(from: SessionRef(id: "s1"), upTo: "u7")).contains("--resume s1 --fork-session --resume-session-at u7"))
        #expect(arguments(nil, resume: "s2").contains("--resume s2") && !arguments(nil, resume: "s2").contains("--fork-session"))
        #expect(ClaudeHarness.environment["CLAUDE_CODE_ENABLE_TODO_TOOLS"] == "1")
    }

    @Test func imagesGoFirstAndOtherFilesAreNamed() throws {
        let folder = try temporaryRoot()
        let image = folder.appending(path: "shot.png"), notes = folder.appending(path: "my notes.txt")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)
        try Data("hi".utf8).write(to: notes)
        let content = ClaudeHarness.content(UserInput(text: "What's here?", attachments: [.init(url: notes), .init(url: image)]))
        guard case .array(let blocks) = content else { Issue.record("not blocks: \(content)"); return }
        #expect(blocks.first == ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw=="]])
        #expect(blocks.last == ["type": "text", "text": .string("What's here?\n\n@\"\(notes.path)\"")])
        #expect(ClaudeHarness.content(UserInput(text: "plain")) == "plain", "no attachments, no blocks")
    }

    @Test func anImageTooBigToSendIsNamedInstead() throws {
        let image = try temporaryRoot().appending(path: "huge.png")
        try Data(count: ClaudeHarness.maxImageBytes + 1).write(to: image)
        #expect(ClaudeHarness.content(UserInput(text: "", attachments: [.init(url: image)])) == .string("@\(image.path)"))
    }

    /// Records every request in the capture, answering none, so the one kept can be answered.
    private static func control(after fixture: String, keeping id: String) throws -> ClaudeControl {
        var control = ClaudeControl()
        for line in try Fixture.lines(fixture) {
            guard let decoded = ClaudeLine(json: line) else { continue }
            _ = control.receive(decoded)
            if decoded.type == "control_request", decoded.requestID == id { return control }
        }
        Issue.record("\(id) was never asked")
        return control
    }
}
