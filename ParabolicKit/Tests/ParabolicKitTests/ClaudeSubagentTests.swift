import Testing
@testable import ParabolicKit

/// The subagents Claude Code runs, from captures of CLI 2.1.352 (`subagent.jsonl`) and 2.1.358 (`subagents/`).
@Suite struct ClaudeSubagentTests {
    private static let haiku = "claude-haiku-5-5"

    /// Every state a subagent was reported in, in order.
    private func reports(_ lines: [String]) -> [Subagent] {
        var parser = ClaudeEventParser()
        return lines.flatMap { parser.parse(line: $0) }.compactMap { if case .subagent(let s) = $0 { s } else { nil } }
    }

    private func reports(_ fixture: String) throws -> [Subagent] { reports(try Fixture.lines(fixture)) }

    /// How each subagent ends up, as a transcript keeps it.
    private func final(_ reports: [Subagent]) -> [Subagent] {
        Transcript(replaying: reports.map(AgentEvent.subagent)).subagents
    }

    @Test(arguments: ["Bash", "AskUserQuestion"])
    func aRequestNamesTheSubagentThatMadeItsCall(tool: String) {
        var parser = ClaudeEventParser()
        _ = parser.parse(line: #"{"type":"assistant","parent_tool_use_id":"child","message":{"content":[{"type":"tool_use","id":"call","name":"\#(tool)","input":{}}]}}"#)
        let events = parser.parse(line: #"{"type":"control_request","request_id":"request","request":{"subtype":"can_use_tool","tool_name":"\#(tool)","tool_use_id":"call","input":{}}}"#)
        let owners = events.map { event -> String? in
            switch event {
            case .approvalRequested(let approval): approval.subagent
            case .questionAsked(let question): question.subagent
            default: nil
            }
        }
        #expect(owners == ["child"])
    }

    @Test func aSubagentRunsIsNamedAndCompletesAfterItsTurn() throws {
        let call = "toolu_01LYwZwXVhKSpNtd4fiKZzAa", title = "List files in current folder"
        #expect(try reports("subagent.jsonl") == [
            Subagent(id: call, title: title),
            Subagent(id: call, title: title, model: Self.haiku),
            Subagent(id: call, title: title, model: Self.haiku, status: .completed),
        ], "each change once, though the end arrives on two lines")

        let events = try Fixture.claudeEvents("subagent.jsonl").map(label)
        let turn = try #require(events.firstIndex { $0.hasPrefix("turnCompleted") })
        let end = try #require(events.firstIndex { $0.hasPrefix("subagent") && $0.hasSuffix("completed") })
        #expect(end > turn)
    }

    /// Only the first level's lines are streamed, so the third is known by its task's parent alone.
    @Test func nestedSubagentsKeepWhoStartedThem() throws {
        let subagents = final(try reports("subagents/nested.jsonl"))
        #expect(subagents.map(\.title) == ["Level one", "Level two", "Level three"])
        #expect(subagents.map(\.parentID) == [nil, subagents[0].id, subagents[1].id])
        #expect(subagents.map(\.model) == [Self.haiku, Self.haiku, nil], "the third's model is never said")
        #expect(subagents.map(\.status) == [.completed, .completed, .completed])
    }

    /// Before the CLI named a task's parent, the line holding the call said it.
    @Test func aNestedCallsLineNamesItsParentWithoutTheTasks() throws {
        let lines = try Fixture.lines("subagents/nested.jsonl").map {
            $0.replacing(#/"parent_task_id":"[^"]*",/#, with: "")
        }
        let subagents = final(reports(lines))
        #expect(subagents.map(\.parentID) == [nil, subagents[0].id, nil])
    }

    /// The CLI reports the failure as a message of the model `<synthetic>`.
    @Test func aFailedSubagentKeepsTheModelItAskedFor() throws {
        let reports = try reports("subagents/failed.jsonl")
        #expect(reports.map(\.model) == [nil, "claude-nonexistent-1", "claude-nonexistent-1"])
        #expect(reports.map(\.status) == [.running, .running, .failed])
    }

    @Test func aStoppedSubagentEndsOnce() throws {
        let reports = try reports("subagents/stopped.jsonl")
        #expect(reports.map(\.status) == [.running, .running, .stopped], "killed, then the notification's stopped")
    }

    /// Two lines tell of an end; either one does alone.
    @Test(arguments: [
        (#""subtype":"task_updated","patch":{"status":"completed"}"#, Subagent.Status.completed),
        (#""subtype":"task_updated","patch":{"status":"failed"}"#, .failed),
        (#""subtype":"task_updated","patch":{"status":"killed"}"#, .stopped),
        (#""subtype":"task_notification","status":"completed""#, .completed),
        (#""subtype":"task_notification","status":"failed""#, .failed),
        (#""subtype":"task_notification","status":"stopped""#, .stopped),
    ])
    func oneEndLineEndsASubagent(fields: String, status: Subagent.Status) {
        #expect(reports([
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_agent"}"#,
            #"{"type":"system",\#(fields),"task_id":"t"}"#,
        ]).map(\.status) == [.running, status])
    }

    @Test func aSubagentSentAnotherMessageRunsAgainUnderTheCallThatStartedIt() throws {
        let reports = try reports("subagents/resumed.jsonl")
        #expect(reports.map(\.status) == [.running, .running, .completed, .running, .completed])
        #expect(Set(reports.map(\.id)) == ["toolu_015fupav7fuQfReHC97MhZNf"])
    }

    /// The app relaunched: this process never saw the first run, and the run's call is the message's.
    @Test func aSubagentOfAnEarlierProcessRunsAgainUnderItsFirstCall() throws {
        let lines = try Fixture.lines("subagents/resumed-later.jsonl")
        let reports = reports(lines)
        let message = "toolu_01Dppqj2wAsQErsZYHS35PN5"
        #expect(lines.contains { $0.contains(#""name":"SendMessage""#) && $0.contains(message) })
        #expect(reports.map(\.status) == [.running, .running, .completed])
        let only = try #require(final(reports).first)
        #expect(final(reports).count == 1)
        #expect(only.id != message)
        #expect(lines.contains { $0.contains(#""parent_tool_use_id":"\#(only.id)""#) })
        #expect(only.title == "Echo" && only.model == Self.haiku)
    }

    @Test func aBackgroundShellCommandIsNoSubagent() throws {
        let lines = try Fixture.lines("subagents/background-bash.jsonl")
        #expect(lines.contains { $0.contains(#""task_type":"local_bash""#) })
        #expect(reports(lines).isEmpty)
    }

    /// What a resumed process said of a subagent that was running when the last one was killed.
    @Test func anEndOfATaskNeverSeenStartingMakesUpNothing() {
        #expect(reports([
            #"{"type":"system","subtype":"task_notification","task_id":"ab20d4cd5558179fc","status":"stopped","reason":"unfinished_at_resume","task_type":"local_agent","summary":"Background agent \"Long sleeper\" didn't finish before the previous session ended"}"#,
        ]).isEmpty)
    }

    @Test func oddTaskLinesAreQuietAndMakeUpNothing() {
        var parser = ClaudeEventParser()
        let nothing = [
            #"{"type":"system","subtype":"task_started"}"#,
            #"{"type":"system","subtype":"task_started","tool_use_id":"c","task_type":"local_agent"}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t","task_type":"local_agent"}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c"}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_workflow"}"#,
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_agent","ambient":true}"#,
            #"{"type":"system","subtype":"task_started","task_id":7,"tool_use_id":"c","task_type":"local_agent"}"#,
            #"{"type":"system","subtype":"task_updated","task_id":"t","patch":{"status":"completed"}}"#,
            #"{"type":"assistant","parent_tool_use_id":"c","agent_id":"t","message":{"model":"claude-haiku-5-5","content":[]}}"#,
            #"{"type":"user","message":{"content":[]},"tool_use_result":"User rejected tool use"}"#,
        ]
        for line in nothing {
            let events = parser.parse(line: line).filter { if case .status = $0 { false } else { true } }
            #expect(events.isEmpty, "\(line): \(events.map(label))")
        }
    }

    @Test func aTaskWithUnknownOrMissingFieldsIsStillFollowed() {
        #expect(reports([
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_agent","new_field":{}}"#,
            #"{"type":"system","subtype":"task_updated","task_id":"t"}"#,
            #"{"type":"system","subtype":"task_updated","task_id":"t","patch":{"status":"paused"}}"#,
            #"{"type":"system","subtype":"task_updated","task_id":"t","patch":"odd"}"#,
            #"{"type":"system","subtype":"task_notification","task_id":"t","status":"evaporated"}"#,
        ]) == [Subagent(id: "c", title: "Subagent")])
    }

    @Test func aTaskWithoutADescriptionIsCalledByItsType() {
        #expect(reports([
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_agent","subagent_type":"reviewer"}"#,
        ]).map(\.title) == ["reviewer"])
    }

    @Test func theModelASubagentRunsOnOutranksTheOneItsLaunchNamed() {
        #expect(reports([
            #"{"type":"system","subtype":"task_started","task_id":"t","tool_use_id":"c","task_type":"local_agent","description":"Look"}"#,
            #"{"type":"assistant","parent_tool_use_id":"c","message":{"model":"claude-haiku-5-5","content":[]}}"#,
            #"{"type":"user","message":{"content":[]},"tool_use_result":{"agentId":"t","resolvedModel":"claude-opus-5-6"}}"#,
        ]).map(\.model) == [nil, "claude-haiku-5-5"])
    }

    /// The parity test reads only the folder above.
    @Test func theSubagentCapturesParseWithoutUnknownEvents() throws {
        for name in ["background-bash", "failed", "nested", "resumed", "resumed-later", "stopped"] {
            let unknown = try Fixture.claudeEvents("subagents/\(name).jsonl").filter { if case .unknown = $0 { true } else { false } }
            #expect(unknown.isEmpty, "\(name): \(unknown.map(label))")
        }
    }
}
