import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ClaudeEventParserTests {
    @Test func createFileFixture() throws {
        let events = try Fixture.claudeEvents("create-file.jsonl")
        let reply = "I created `hello.txt` in the working directory containing \"parabolic\"."
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working",
            "session f315f34b-c454-4ca4-85ff-dd989899a9dc claude-haiku-5-5",
            "tool toolu_01JdDoYKwwv6g1FY54JaYfzt Write hello.txt",
            "fileChange /private/tmp/claude-501/s/061779757680/scratchpad/claude-scratch/hello.txt",
            "toolFinished toolu_01JdDoYKwwv6g1FY54JaYfzt error=false",
            "message msg_011ChzCmxu4WYLr9K2QDSrLm:0 \(reply)",
            "turnCompleted interrupted=false \(reply)",
            "status idle",
        ])

        let streamed = events.compactMap { e -> String? in
            if case .assistantDelta("msg_011ChzCmxu4WYLr9K2QDSrLm:0", let t) = e { t } else { nil }
        }
        #expect(streamed.joined() == reply, "deltas share the final message's id and add up to its text")

        let call = try #require(events.lazy.compactMap { e -> ToolCall? in
            if case .toolStarted(let c) = e { c } else { nil }
        }.first)
        let input = try JSONSerialization.jsonObject(with: Data(call.inputJSON.utf8)) as? [String: String]
        #expect(input?["content"] == "parabolic\n")

        let output = events.lazy.compactMap { e -> String? in
            if case .toolFinished(_, let r) = e { r.output } else { nil }
        }.first
        #expect(output?.hasPrefix("File created successfully") == true)

        let summary = try #require(turnSummaries(events).first)
        #expect(summary.inputTokens == 4 + 23792 + 27144)
        #expect(summary.outputTokens == 133)
        #expect(summary.durationMs == 2039)
        #expect(abs((summary.costUSD ?? 0) - 0.00509674) < 1e-9)
    }

    @Test func resumeFixture() throws {
        let events = try Fixture.claudeEvents("resume.jsonl")
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working",
            "session f315f34b-c454-4ca4-85ff-dd989899a9dc claude-haiku-5-5",
            "message msg_011ChzCn7rKEsTBDBCpMaTJ8:0 parabolic",
            "turnCompleted interrupted=false parabolic",
            "status idle",
        ])
    }

    /// Both fixtures come from the real CLI talking to a stand-in for the API: see capture-limit.py.
    @Test func aUsageLimitSaysWhenItResets() throws {
        #expect(try Fixture.claudeEvents("usage-limit.jsonl").map(label).suffix(2) == [
            "limitReached You've hit your 5-hour limit · resets Jan 1, 2100 at 12am (UTC) 4102444800", "status idle"])
        // A CLI that doesn't name the error.
        var parser = ClaudeEventParser()
        let unnamed = try Fixture.lines("usage-limit.jsonl").map { $0.replacing(#""api_error": "usage_limit_reached""#, with: #""x": 1"#) }
        #expect(unnamed.flatMap { parser.parse(line: $0) }.contains { if case .limitReached(_, .some) = $0 { true } else { false } })
    }

    /// The CLI calls this "rejected" too, only without a reset.
    @Test func aBusyServerIsNotAUsageLimit() throws {
        let busy = try Fixture.lines("server-limit.jsonl")
        var parser = ClaudeEventParser()
        func fails(_ events: [AgentEvent]) -> Bool { events.contains { if case .turnFailed = $0 { true } else { false } } }
        #expect(fails(busy.flatMap { parser.parse(line: $0) }))
        // Nor is it one after a limit that has since cleared.
        _ = try Fixture.lines("usage-limit.jsonl").map { parser.parse(line: $0) }
        #expect(fails(busy.flatMap { parser.parse(line: $0) }))
    }

    @Test func interruptFixture() throws {
        let events = try Fixture.claudeEvents("interrupt.jsonl")
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working",
            "session f7e97d17-ce1c-4bd1-88fe-2e09f538f3d2 claude-haiku-5-5",
            "turnCompleted interrupted=true ",
            "status idle",
            "status working",
            "message msg_011ChzCnXqTfJDhbHfZ5vyci:0 ok",
            "turnCompleted interrupted=false ok",
            "status idle",
        ])
        let costs = turnSummaries(events).map { $0.costUSD ?? 0 }
        #expect(costs.count == 2)
        #expect(abs(costs[0] - 0.00131936) < 1e-9, "per-turn cost, not the session total")
        #expect(abs(costs[1] - 0.00525136) < 1e-9, "per-turn cost, not the session total")
    }

    /// Synthetic: the recorded fixtures redact thinking text, so none of them streams any.
    static let thinkingLines = [
        #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_t"}},"session_id":"s"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}},"api_message_id":"msg_t"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Read the "}},"api_message_id":"msg_t"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"file first."}},"api_message_id":"msg_t"}"#,
        #"{"type":"assistant","message":{"id":"msg_t","content":[{"type":"thinking","thinking":"Read the file first.","signature":"sig"}]}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"api_message_id":"msg_t"}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Done."}},"api_message_id":"msg_t"}"#,
        #"{"type":"assistant","message":{"id":"msg_t","content":[{"type":"text","text":"Done."}]}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s"}"#,
    ]

    @Test func aThinkingBlockEndsInAPersistedReasoningMessage() {
        var parser = ClaudeEventParser()
        let events = Self.thinkingLines.flatMap { parser.parse(line: $0) }
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working",
            "reasoningMessage msg_t:0 Read the file first.",
            "message msg_t:1 Done.",
            "turnCompleted interrupted=false Done.",
            "status idle",
        ])
    }

    @Test func deniedToolCallFailsItsCard() throws {
        let events = try Fixture.claudeEvents("permission-denied.jsonl")
        let denied = events.compactMap { e -> ToolResult? in
            if case .toolFinished(_, let r) = e, r.isError { r } else { nil }
        }
        #expect(denied.map(\.output) == ["This Bash command contains multiple operations. The following part requires approval: git init"])
        #expect(events.filter { !isIncidental($0) }.map(label).suffix(2).first?.hasPrefix("turnCompleted interrupted=false I created `denied.txt`") == true)
    }

    @Test func aKnownLineWithAnOddFieldStillParses() {
        var parser = ClaudeEventParser()
        let line = #"{"type":"system","subtype":"init","session_id":"s1","model":"m","message":"a string where an object usually is"}"#
        #expect(parser.parse(line: line).map(label) == ["status working", "session s1 m"])
    }

    @Test func unrecognizedLinesAreKeptAsUnknown() {
        var parser = ClaudeEventParser()
        #expect(parser.parse(line: #"{"type":"brand_new","x":1}"#).map(label) == ["unknown brand_new"])
        #expect(parser.parse(line: #"{"type":"system","subtype":"brand_new"}"#).map(label) == ["unknown system/brand_new"])
        #expect(parser.parse(line: "not json").map(label) == ["unknown invalid-json"])
        #expect(parser.parse(line: "").isEmpty)
    }

    @Test func errorResultFailsTheTurn() {
        var parser = ClaudeEventParser()
        let line = #"{"type":"result","subtype":"error_max_turns","is_error":true,"session_id":"s","errors":["Reached max turns"]}"#
        #expect(parser.parse(line: line).map(label) == ["turnFailed Reached max turns", "status idle"])
    }

    @Test(arguments: [
        ("Bash", #"{"command":"ls -la\necho hi","description":"list"}"#, "ls -la"),
        ("Grep", #"{"pattern":"TODO","path":"src"}"#, "TODO"),
        ("Glob", #"{"pattern":"**/*.swift"}"#, "**/*.swift"),
        ("Read", #"{"file_path":"/work/a/b.swift"}"#, "a/b.swift"),
        ("Edit", #"{"file_path":"/elsewhere/c.swift","old_string":"x","new_string":"y"}"#, "/elsewhere/c.swift"),
        ("TodoWrite", #"{"todos":[]}"#, #"{"todos":[]}"#),
        ("ListAgents", "{}", ""),
        ("ToolSearch", #"{"max_results":5,"query":"select:SendMessage"}"#, "select:SendMessage"),
        ("CustomTool", #"{"alpha":"a","prompt":"p\nmore","url":"u"}"#, "p"),
        ("CustomTool", #"{"zeta":"z","beta":"b","query":""}"#, "b"),
        ("CustomTool", #"{"count":2}"#, #"{"count":2}"#),
    ])
    func toolSummaries(tool: String, input: String, summary: String) throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(input.utf8))
        #expect(ToolSummary.line(tool: tool, input: value, cwd: "/work") == summary)
    }

    @Test func anApprovalForAnUnlistedToolShowsItsWholeInput() throws {
        var parser = ClaudeEventParser()
        let events = parser.parse(line: #"{"type":"control_request","request_id":"r","request":{"subtype":"can_use_tool","tool_name":"CustomTool","input":{"query":"a","force":true}}}"#)
        guard case .approvalRequested(let approval)? = events.first else { Issue.record("no approval"); return }
        #expect(approval.summary == "a")
        #expect(approval.detail == "force: true\nquery: a")
    }
}

func turnSummaries(_ events: [AgentEvent]) -> [TurnSummary] {
    events.compactMap { if case .turnCompleted(let s) = $0 { s } else { nil } }
}
