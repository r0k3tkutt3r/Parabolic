import Foundation
import Testing
@testable import ParabolicKit

enum CodexFixture {
    static let dir = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../../Fixtures/codex")
        .standardized

    static func lines(_ name: String) throws -> [CodexLine] {
        let text = try String(contentsOf: dir.appending(path: name), encoding: .utf8)
        return text.split(separator: "\n").compactMap { CodexLine(String($0)) }
    }

    /// Replays a capture the way CodexAppServer routes it: only thread-scoped notifications and
    /// requests reach the parser. With `answering`, each approval is answered as the harness would.
    static func events(_ name: String, folder: String? = nil, answering: Bool = true) throws -> [AgentEvent] {
        var parser = CodexEventParser(folder: folder)
        var events: [AgentEvent] = []
        for line in try lines(name) where line.threadID != nil {
            let produced = parser.parse(line)
            events += produced
            for event in produced where answering {
                switch event {
                case .approvalRequested(let approval): _ = parser.answer(approval.id)
                case .questionAsked(let question): _ = parser.answer(question.id)
                default: break
                }
            }
        }
        return events
    }

    static func folder(_ scenario: String) -> String {
        "/private/tmp/claude-501/s/061779757680/scratchpad/cap-\(scenario)"
    }
}

@Suite struct CodexEventParserTests {
    @Test func plainReply() throws {
        let events = try CodexFixture.events("plain.jsonl")
        let id = "msg_0ed351c6e358246f016b1ef1ee475087d0b8990ca43ddd6bfc"
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working",
            "message \(id) hello from codex",
            "turnCompleted interrupted=false hello from codex",
            "status idle",
        ])
        let streamed = events.compactMap { e -> String? in
            if case .assistantDelta(id, let t) = e { t } else { nil }
        }
        #expect(streamed.joined() == "hello from codex", "deltas share the final message's id")
        let summary = try #require(turnSummaries(events).first)
        #expect(summary.inputTokens == 16091)
        #expect(summary.outputTokens == 8)
        #expect(summary.durationMs == 3013)
    }

    @Test func approvedShellCommand() throws {
        let events = try CodexFixture.events("approve.jsonl", folder: CodexFixture.folder("approve"))
        let exec = "exec-b57dd221-2a55-4cab-8e1b-3e92ec1e8c2b"
        let labels = events.filter { !isIncidental($0) }.map(label)
        #expect(labels.drop(while: { !$0.hasPrefix("tool ") }).prefix(3) == [
            "tool \(exec) Shell touch made.txt && test -f made.txt",
            "approval \(exec) Shell touch made.txt && test -f made.txt",
            "toolFinished \(exec) error=false",
        ])
        #expect(!labels.contains { $0.hasPrefix("approvalResolved") }, "an answered request resolves silently")
        #expect(labels.suffix(2) == ["turnCompleted interrupted=false It worked—`made.txt` was created successfully.",
                                     "status idle"])

        let call = try #require(events.lazy.compactMap { e -> ToolCall? in
            if case .toolStarted(let c) = e { c } else { nil }
        }.first)
        let input = try JSONSerialization.jsonObject(with: Data(call.inputJSON.utf8)) as? [String: Any]
        #expect(input?["command"] as? String == "/bin/zsh -lc 'touch made.txt && test -f made.txt'")
    }

    @Test(arguments: [
        (#"[{"type":"search","command":"rg foo"}]"#, ToolActivity.searching),
        (#"[{"type":"read","command":"cat a"},{"type":"read","command":"cat b"}]"#, .reading),
        (#"[{"type":"listFiles","command":"ls"},{"type":"search","command":"rg x"}]"#, .searching),
        (#"[{"type":"read","command":"cat a"},{"type":"search","command":"rg x"}]"#, .running),
        (#"[{"type":"unknown","command":"make"}]"#, .running),
        ("[]", .running),
    ])
    func aCommandIsNamedForWhatItsActionsDo(actions: String, expected: ToolActivity) throws {
        var parser = CodexEventParser()
        let line = try #require(CodexLine("""
        {"method":"item/started","params":{"item":{"type":"commandExecution","id":"exec-1","command":"/bin/zsh -lc 'x'","cwd":"/w","commandActions":\(actions),"status":"inProgress"},"threadId":"t","turnId":"u"}}
        """))
        let call = try #require(parser.parse(line).compactMap { e -> ToolCall? in
            if case .toolStarted(let c) = e { c } else { nil }
        }.first)
        #expect(call.name == "Shell")
        #expect(call.activity == expected)
    }

    @Test func anApprovalNobodyAnsweredLapsesWhenTheServerResolvesIt() throws {
        let events = try CodexFixture.events("approve.jsonl", answering: false)
        #expect(events.map(label).contains("approvalResolved exec-b57dd221-2a55-4cab-8e1b-3e92ec1e8c2b expired"))
    }

    @Test func declinedShellCommand() throws {
        let events = try CodexFixture.events("decline.jsonl")
        let exec = "exec-1a2d39eb-d699-42cd-9b98-8e66f769720e"
        #expect(events.map(label).filter { $0.contains(exec) } == [
            "tool \(exec) Shell touch made.txt",
            "approval \(exec) Shell touch made.txt",
            "toolFinished \(exec) error=true",
        ])
        let result = events.lazy.compactMap { e -> ToolResult? in
            if case .toolFinished(exec, let r) = e { r } else { nil }
        }.first
        #expect(result?.output == "Declined.")
    }

    /// Refused, these still leave the command's own step with something to show.
    @Test(arguments: [#""networkApprovalContext":{"host":"example.com"}"#, #""approvalId":"part-2""#])
    func anApprovalOfPartOfACommandNamesNoCall(extra: String) throws {
        var parser = CodexEventParser()
        let line = try #require(CodexLine(#"{"method":"item/commandExecution/requestApproval","id":7,"params":{"threadId":"t","turnId":"u","itemId":"exec-1","command":"make","cwd":"/w","# + extra + "}}"))
        guard case .approvalRequested(let approval)? = parser.parse(line).first else { Issue.record("no approval"); return }
        #expect(approval.call == nil)
    }

    @Test func approvalCarriesTheModelsReasonAndTheFullCommand() throws {
        var parser = CodexEventParser()
        let line = try #require(CodexLine(#"""
        {"method":"item/commandExecution/requestApproval","id":7,"params":{"threadId":"t","turnId":"u","itemId":"exec-1","command":"/bin/zsh -lc 'cd sub && make'","cwd":"/w","reason":"Build needs the network","commandActions":[{"type":"unknown","command":"cd sub"},{"type":"unknown","command":"make"}]}}
        """#))
        let approval = Approval(id: ApprovalID("exec-1"), tool: "Shell", summary: "cd sub && make",
                                note: "Build needs the network", grant: Grant([.sameCommand], lasts: .codexSession), call: "exec-1")
        #expect(parser.parse(line) == [.approvalRequested(approval)])
        #expect(parser.answer(approval.id)?.request == .int(7))
        #expect(parser.answer(ApprovalID("exec-2")) == nil, "only a pending request can be answered")
    }

    @Test func streamedCommandOutputAndANonZeroExit() throws {
        let events = try CodexFixture.events("command-output.jsonl")
        let exec = "exec-2b1248ca-8821-4172-a24a-1ce20f00e69d"
        let chunks = events.compactMap { e -> String? in
            if case .toolOutput(exec, let c) = e { c } else { nil }
        }
        #expect(chunks == ["line2\n", "line3\n"])
        let result = events.lazy.compactMap { e -> ToolResult? in
            if case .toolFinished(exec, let r) = e { r } else { nil }
        }.first
        #expect(result == ToolResult(output: "line1\nline2\nline3\n", isError: true))
        #expect(events.map(label).contains("tool \(exec) Shell for i in 1 2 3; do echo line$i; sleep 1; done; exit 3"))
    }

    @Test func fileChangeAsksThenReportsEachFile() throws {
        let folder = CodexFixture.folder("filechange")
        let events = try CodexFixture.events("file-change.jsonl", folder: folder)
        let item = "exec-f2e1fc3e-6357-4b06-8c5e-7da51380b4b2"
        #expect(events.map(label).filter { $0.contains(item) || $0.hasPrefix("fileChange") } == [
            "tool \(item) Edit notes.txt",
            "approval \(item) Edit notes.txt",
            "fileChange \(folder)/notes.txt",
            "toolFinished \(item) error=false",
        ])
        let approval = try #require(events.lazy.compactMap { e -> Approval? in
            if case .approvalRequested(let a) = e { a } else { nil }
        }.first)
        #expect(approval.detail == "notes.txt\nhello notes\n")
        #expect(events.contains(.fileChange(id: item, path: "\(folder)/notes.txt", diff: "hello notes\n")))
    }

    @Test func steeringFoldsIntoTheRunningTurn() throws {
        let events = try CodexFixture.events("steer.jsonl")
        let labels = events.filter { !isIncidental($0) }.map(label)
        #expect(labels.filter { $0.hasPrefix("status") || $0.hasPrefix("turn") } ==
                ["status working", "turnCompleted interrupted=false STEERED", "status idle"],
                "one turn, ended by the steered answer")
        #expect(labels.filter { $0.hasPrefix("message") }.count == 2)
        #expect(!labels.contains { $0.hasPrefix("turnFailed") }, "an error Codex retries is not a failure")
    }

    @Test func interruptedTurn() throws {
        let events = try CodexFixture.events("interrupt.jsonl")
        #expect(events.filter { !isIncidental($0) }.map(label) == [
            "status working", "turnCompleted interrupted=true ", "status idle",
        ])
    }

    @Test func compactionShowsAsACard() throws {
        let events = try CodexFixture.events("compact.jsonl")
        let item = "01a270e3-439a-7523-bc0d-0b7cf882b80d"
        #expect(events.filter { !isIncidental($0) }.map(label).suffix(5) == [
            "status working",
            "tool \(item) Compact Compacting the conversation",
            "toolFinished \(item) error=false",
            "turnCompleted interrupted=false ",
            "status idle",
        ])
    }

    @Test func resumedThreadRecallsTheCodeword() throws {
        let events = try CodexFixture.events("resume.jsonl")
        #expect(turnSummaries(events).map(\.finalText) == ["OK", "PAPAYA-42"])
    }

    @Test func everyCaptureParsesWithoutUnknownEvents() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: CodexFixture.dir.path).filter { $0.hasSuffix(".jsonl") }
        #expect(names.count == 20)
        for name in names {
            let unknown = try CodexFixture.events(name).compactMap { e -> String? in
                if case .unknown(let type, _) = e { type } else { nil }
            }
            #expect(unknown.isEmpty, "\(name): \(unknown)")
        }
    }

    @Test func unrecognizedLinesAreKept() throws {
        var parser = CodexEventParser()
        let notice = try #require(CodexLine(#"{"method":"thread/brandNew","params":{"threadId":"t"}}"#))
        #expect(parser.parse(notice).map(label) == ["unknown thread/brandNew"])
        let item = try #require(CodexLine(#"{"method":"item/completed","params":{"threadId":"t","item":{"type":"brandNew","id":"w1"}}}"#))
        #expect(parser.parse(item).map(label) == ["unknown item/brandNew"])
        let ask = try #require(CodexLine(#"{"method":"item/tool/brandNew","id":3,"params":{"threadId":"t"}}"#))
        #expect(parser.parse(ask).map(label) == ["unknown item/tool/brandNew"])
    }

    @Test func aFailedTurnReportsCodexsReason() throws {
        var parser = CodexEventParser()
        let lines = [
            #"{"method":"turn/started","params":{"threadId":"t","turn":{"id":"u","status":"inProgress"}}}"#,
            #"{"method":"error","params":{"threadId":"t","turnId":"u","willRetry":false,"error":{"message":"Quota exceeded"}}}"#,
            #"{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","status":"failed","error":null}}}"#,
        ]
        let events = lines.compactMap(CodexLine.init).flatMap { parser.parse($0) }
        #expect(events.map(label) == ["status working", "turnFailed Quota exceeded", "status idle"])
    }

    @Test func shellWrapperIsStrippedFromSummaries() {
        #expect(CodexEventParser.unwrapShell("/bin/zsh -lc 'ls -la'") == "ls -la")
        #expect(CodexEventParser.unwrapShell(#"bash -lc "echo hi""#) == "echo hi")
        #expect(CodexEventParser.unwrapShell("python3 x.py") == "python3 x.py")
    }

    @Test func aReviewIsOneCardAroundItsStepsThenItsFindings() throws {
        let transcript = Transcript(replaying: try CodexFixture.events("review.jsonl"))
        guard case .tool(let card)? = transcript.items.first else { Issue.record("no review card"); return }
        #expect(card.call.name == "Review" && card.call.summary == "current changes")
        #expect(card.result?.isError == false, "closed by leaving review mode, not by the turn ending")
        guard case .turnEnd(_, let summary)? = transcript.items.last else { Issue.record("no end"); return }
        #expect(summary.finalText.contains("add"))
    }

    @Test func aReviewerApprovedCommandJustRuns() throws {
        let labels = try CodexFixture.events("auto-review.jsonl").map(label)
        #expect(!labels.contains { $0.hasPrefix("approval ") || $0.hasPrefix("notice") })
        #expect(labels.contains { $0.hasPrefix("toolFinished") && $0.hasSuffix("error=false") })
    }

    /// The captured approval with its verdict changed: a refusal is not something to provoke for real.
    @Test func aReviewerDeniedCommandSaysWhatAndWhy() throws {
        let line = try #require(CodexFixture.lines("auto-review.jsonl").first { $0.method == "item/autoApprovalReview/completed" })
        let denied = line.raw.replacing(#""status":"approved""#, with: #""status":"denied""#)
        var parser = CodexEventParser()
        guard case .notice(let text)? = parser.parse(try #require(CodexLine(denied))).first else { Issue.record("no notice"); return }
        #expect(text.hasPrefix("Codex's reviewer denied: touch $HOME/.parabolic-probe"))
        #expect(text.split(separator: "\n").count == 2, "the reason follows")
    }
}
