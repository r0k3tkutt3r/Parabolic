import Foundation
import Testing
@testable import ParabolicKit

@Suite struct TranscriptTests {
    @Test func deltasStreamIntoOneRowThatTheFinalMessageSettles() {
        var t = Transcript()
        t.apply(.assistantDelta(id: "m:0", text: "Hel"))
        t.apply(.assistantDelta(id: "m:0", text: "lo"))
        #expect(t.items == [.assistant(id: "m:0", text: "Hello", isStreaming: true)])
        t.apply(.assistantMessage(id: "m:0", text: "Hello!"))
        #expect(t.items == [.assistant(id: "m:0", text: "Hello!", isStreaming: false)])
    }

    @Test func toolOutputAndFinishUpdateTheCardInPlace() {
        let call = ToolCall(id: "t1", name: "Bash", inputJSON: "{}", summary: "ls")
        var t = Transcript()
        t.apply(.toolStarted(call))
        t.apply(.toolOutput(id: "t1", chunk: "a\n"))
        t.apply(.toolOutput(id: "t1", chunk: "b\n"))
        #expect(t.items == [.tool(ToolCard(call: call, output: "a\nb\n"))])
        t.apply(.toolFinished(id: "t1", result: ToolResult(output: "a\nb\n", isError: false)))
        #expect(t.items == [.tool(ToolCard(call: call, output: "a\nb\n", result: ToolResult(output: "a\nb\n", isError: false)))])
    }

    @Test func createFileFixtureRendersUserToolReplyAndTurnEnd() throws {
        let events = [AgentEvent.userMessage(id: "u1", text: "make hello.txt")]
            + (try Fixture.claudeEvents("create-file.jsonl"))
        var t = Transcript()
        var sawWorking = false
        for e in events {
            t.apply(e)
            if t.status == .working { sawWorking = true }
        }
        #expect(sawWorking)
        #expect(t.status == .idle)
        #expect(t.items.map(\.id) == ["u1", "toolu_01JdDoYKwwv6g1FY54JaYfzt", "msg_011ChzCmxu4WYLr9K2QDSrLm:0", t.items.last?.id])
        guard case .tool(let card) = t.items[1] else { Issue.record("expected tool card"); return }
        #expect(card.call.summary == "hello.txt")
        #expect(!card.isRunning)
        guard case .assistant(_, let text, let streaming) = t.items[2] else { Issue.record("expected assistant row"); return }
        #expect(text.hasPrefix("I created `hello.txt`"))
        #expect(!streaming)
        guard case .turnEnd(_, let summary) = t.items[3] else { Issue.record("expected turn end"); return }
        #expect(!summary.interrupted)
    }

    @Test(arguments: ["create-file.jsonl", "resume.jsonl", "interrupt.jsonl"])
    func replayingPersistedEventsRebuildsTheLiveRows(fixture: String) throws {
        let events = try Fixture.claudeEvents(fixture)
        let live = Transcript(replaying: events)
        let restored = Transcript(replaying: events.filter(\.isPersisted))
        #expect(restored.items == live.items)
        #expect(restored.status == live.status)
    }

    @Test func replayingPersistedEventsRebuildsReasoningRows() {
        var parser = ClaudeEventParser()
        let events = ClaudeEventParserTests.thinkingLines.flatMap { parser.parse(line: $0) }
        let live = Transcript(replaying: events)
        #expect(live.items.first == .reasoning(id: "msg_t:0", text: "Read the file first.", isStreaming: false))
        #expect(Transcript(replaying: events.filter(\.isPersisted)).items == live.items)
    }

    @Test func interruptClosesStreamingRowsAndRunningTools() {
        let call = ToolCall(id: "t1", name: "Bash", inputJSON: "{}", summary: "sleep 9")
        var t = Transcript()
        t.apply(.assistantDelta(id: "m:0", text: "Working"))
        t.apply(.toolStarted(call))
        t.apply(.turnCompleted(TurnSummary(finalText: "", interrupted: true)))
        guard case .assistant(_, "Working", let streaming) = t.items[0] else { Issue.record("expected assistant row"); return }
        #expect(!streaming)
        guard case .tool(let card) = t.items[1] else { Issue.record("expected tool card"); return }
        #expect(!card.isRunning)
        guard case .turnEnd(_, let summary) = t.items[2] else { Issue.record("expected turn end"); return }
        #expect(summary.interrupted)
    }

    @Test func rowIDsStayUniqueAcrossTurns() throws {
        let events = try Fixture.claudeEvents("interrupt.jsonl") + [.turnFailed("boom"), .unknown(type: "x", raw: "{}")]
        let ids = Transcript(replaying: events).items.map(\.id)
        #expect(Set(ids).count == ids.count, "\(ids)")
    }
}
