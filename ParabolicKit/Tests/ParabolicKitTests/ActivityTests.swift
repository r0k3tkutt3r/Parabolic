import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ActivityTests {
    private func call(_ name: String, input: String = "{}", id: String = "t1") -> ToolCall {
        ToolCall(id: id, name: name, inputJSON: input, summary: "")
    }

    @Test(arguments: [
        ("Read", ToolActivity.reading), ("NotebookRead", .reading),
        ("Grep", .searching), ("Glob", .searching), ("LS", .searching), ("ToolSearch", .searching),
        ("WebSearch", .browsing), ("WebFetch", .browsing),
        ("Edit", .editing), ("MultiEdit", .editing), ("Write", .editing), ("NotebookEdit", .editing),
        ("Bash", .running), ("BashOutput", .running), ("Shell", .running),
        ("Task", .delegating), ("Agent", .delegating),
        ("TodoWrite", .planning), ("ExitPlanMode", .planning),
        ("Compact", .compacting),
        ("mcp__github__list_issues", .other), ("Whatever", .other),
    ])
    func toolsAreNamedForWhatTheyDo(name: String, expected: ToolActivity) {
        #expect(call(name).activity == expected)
        #expect(call(name.uppercased()).activity == expected, "names match regardless of case")
    }

    @Test func aMalformedInputIsStillJustACommand() {
        #expect(call("Shell", input: "not json").activity == .running)
        #expect(call("Shell", input: #"{"actions":"read"}"#).activity == .running)
        #expect(call("Shell", input: #"{"actions":["read",1]}"#).activity == .running)
    }

    @Test func anIdleTranscriptHasNoActivity() {
        #expect(Transcript().activity == nil)
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.status(.idle))
        #expect(t.activity == nil)
    }

    @Test func aTurnWithNothingLiveIsThinking() {
        var t = Transcript()
        t.apply(.status(.working))
        #expect(t.activity == .thinking)
        t.apply(.userMessage(id: "u", text: "hi"))
        #expect(t.activity == .thinking)
    }

    @Test func theLiveRowSaysWhatTheAgentIsDoing() {
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.reasoningDelta(id: "r", text: "hm"))
        #expect(t.activity == .reasoning)
        t.apply(.reasoningMessage(id: "r", text: "hm"))
        #expect(t.activity == .thinking)
        t.apply(.assistantDelta(id: "a", text: "Let me look"))
        #expect(t.activity == .writing)
        t.apply(.assistantMessage(id: "a", text: "Let me look"))
        t.apply(.toolStarted(call("Grep")))
        #expect(t.activity == .tool(.searching))
        t.apply(.toolFinished(id: "t1", result: ToolResult(output: "", isError: false)))
        #expect(t.activity == .thinking, "a finished tool is not live")
    }

    @Test func theLastLiveRowWins() {
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.assistantDelta(id: "a", text: "Running it"))
        t.apply(.toolStarted(call("Bash")))
        #expect(t.activity == .tool(.running))
        t.apply(.toolStarted(call("Edit", id: "t2")))
        #expect(t.activity == .tool(.editing))
        t.apply(.toolFinished(id: "t2", result: ToolResult(output: "", isError: false)))
        #expect(t.activity == .tool(.running), "the earlier tool is still running")
    }

    @Test func aPendingApprovalOverridesWhateverIsLive() {
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.toolStarted(call("Bash")))
        t.apply(.approvalRequested(Approval(id: ApprovalID("a1"), tool: "Bash", summary: "rm x", detail: nil)))
        #expect(t.activity == .awaitingApproval)
        t.apply(.approvalResolved(id: ApprovalID("a1"), decision: .allowOnce))
        #expect(t.activity == .tool(.running))
    }

    @Test func aFinishedTurnHasNoActivity() {
        var t = Transcript()
        t.apply(.status(.working))
        t.apply(.assistantDelta(id: "a", text: "done"))
        t.apply(.assistantMessage(id: "a", text: "done"))
        t.apply(.status(.finished))
        #expect(t.activity == nil)
    }
}
