import Foundation
import Testing
@testable import ParabolicKit

/// Each rule, fed from a real session that read files, ran a noisy command and kept a to-do list.
@Suite struct OutputFilterTests {
    let claude: [TranscriptItem]
    let codex: [TranscriptItem]

    init() throws {
        claude = Transcript(replaying: try Fixture.claudeEvents("heavy-tools.jsonl")).items
        codex = Transcript(replaying: try CodexFixture.events("heavy-tools.jsonl", folder: Self.codexFolder)).items
    }

    static let codexFolder = "/private/tmp/claude-501/s/326224782459/scratchpad/codexheavy"
    static let sources = ["alpha", "beta", "gamma", "delta", "epsilon"].map { "src/\($0).py" }

    private func tools(_ items: [TranscriptItem]) -> [ToolCard] {
        items.compactMap { if case .tool(let card) = $0 { card } else { nil } }
    }

    private func noisy(_ items: [TranscriptItem]) throws -> ToolCard {
        try #require(tools(items).first { $0.call.summary == "sh noisy.sh" })
    }

    private func card(_ name: String, id: String = "t", input: String = "{}", _ output: String, isError: Bool = false) -> ToolCard {
        ToolCard(call: ToolCall(id: id, name: name, inputJSON: input, summary: ""),
                 result: ToolResult(output: output, isError: isError))
    }

    /// The rows with step groups opened, for the rules about what's inside them.
    private func unfolded(_ items: [TranscriptItem]) -> [TranscriptEntry] {
        OutputFilter.entries(items).flatMap { if case .steps(let run) = $0 { run.entries } else { [$0] } }
    }

    // MARK: File reads

    @Test func aFileReadIsItsPathAndLength() {
        // The fixture's files hold 4 to 8 functions of three lines each.
        let expected = zip(Self.sources, [12, 15, 18, 21, 24])
        for items in [claude, codex] {
            let reads = tools(items).filter { $0.activity == .reading }
            #expect(reads.count == 5)
            for (path, lines) in expected {
                let read = reads.first { OutputFilter.title(of: $0).detail == path }
                #expect(read.map { OutputFilter.title(of: $0).name } == "Read")
                #expect(read.map { OutputFilter.output(of: $0) } == .file(lines: lines), "\(path)")
            }
        }
    }

    @Test func aFailedReadStillSaysWhy() {
        #expect(OutputFilter.output(of: card("Read", "File does not exist.", isError: true)) == .text("File does not exist."))
    }

    @Test func aReadStillRunningShowsWhatHasArrived() {
        let call = ToolCall(id: "t", name: "Shell", inputJSON: #"{"actions":["read"]}"#, summary: "")
        #expect(OutputFilter.output(of: ToolCard(call: call, output: "a\nb")) == .text("a\nb"))
    }

    @Test func partOfAFileCountsItsLastBlankLine() {
        let text = "7\tlet a = 1\n8\t"
        #expect(OutputFilter.output(of: card("Read", input: #"{"limit":2}"#, text)) == .file(lines: 2))
        #expect(OutputFilter.output(of: card("Read", text)) == .file(lines: 1))
    }

    @Test func windowsLineEndingsCount() {
        let cat = card("Shell", input: #"{"actions":["read"]}"#, "a\r\nb\r\nc\r\n")
        #expect(OutputFilter.output(of: cat) == .file(lines: 3))
    }

    @Test func aNoticeInPlaceOfTheFileCanBeOpened() {
        let notice = "<system-reminder>Warning: the file exists but the contents are empty.</system-reminder>"
        #expect(OutputFilter.output(of: card("Read", notice)) == .text(notice))
    }

    @Test func aGoalReportedAgainAfterARelaunchAddsNoRow() throws {
        let events = try CodexFixture.events("heavy-tools.jsonl", folder: Self.codexFolder)
        var transcript = Transcript(replaying: events)
        let rows = transcript.items.count
        var relaunched = CodexEventParser()
        let goals = try CodexFixture.lines("heavy-tools.jsonl").filter { $0.method == "thread/goal/updated" }
        goals.flatMap { relaunched.parse($0) }.forEach { transcript.apply($0) }
        #expect(transcript.items.count == rows)
    }

    @Test func notesAfterTheFileAreNotItsLines() {
        #expect(OutputFilter.output(of: card("Read", "1\ta\n2\tb\n\n<system-reminder>\nnote\n</system-reminder>")) == .file(lines: 2))
        #expect(OutputFilter.output(of: card("Read", "")) == .file(lines: nil))
    }

    // MARK: Shell output

    @Test func shellOutputShowsItsLastTwentyLines() throws {
        for items in [claude, codex] {
            guard case .tail(let end, let hidden, let all) = OutputFilter.output(of: try noisy(items)) else {
                Issue.record("expected a tail"); continue
            }
            let lines = end.components(separatedBy: "\n")
            #expect(lines.count == 20)
            #expect(lines.first == "ok   test 23 passed")
            #expect(lines.last == "All 40 tests passed")
            #expect(all.hasPrefix("Building widgets\n"))
            #expect(all.components(separatedBy: "\n").count == hidden + 20)
            #expect(all.hasSuffix(end))
        }
    }

    @Test func twentyLinesOfShellOutputAreShownWhole() {
        let twenty = (1...20).map(String.init).joined(separator: "\n")
        #expect(OutputFilter.output(of: card("Bash", twenty + "\n")) == .text(twenty))
        #expect(OutputFilter.output(of: card("Grep", twenty + "\n21")) == .text(twenty + "\n21"), "only shells are cut")
    }

    // MARK: Terminal noise

    @Test func terminalNoiseIsStripped() throws {
        let expected = (["Building widgets", "", "Progress: 100%"] + (1...40).map { "ok   test \($0) passed" }
                        + ["", "All 40 tests passed"]).joined(separator: "\n")
        for items in [claude, codex] {
            #expect(OutputFilter.cleaned(try noisy(items).result?.output ?? "") == expected)
        }
    }

    @Test(arguments: [
        ("a\r\nb\r\n", "a\nb"),
        ("10%\r50%\r100%\r\nok", "100%\nok"),
        ("\u{1B}]0;title\u{07}x\u{1B}]8;;http://e.com\u{1B}\\link\u{1B}[K\u{1B}(B\u{1B}[?25l", "xlink"),
        ("  indented\n\n \n\t\nnext", "  indented\n\nnext"),
        ("[1] array[0m]", "[1] array[0m]"),
        ("", ""),
        ("50%\r100%\r", "100%"),
        ("a\r\u{1B}[0m\nb", "a\nb"),
        ("a\n\u{A0}\n\u{3000}\u{85}\n \u{301}\nb", "a\n\nb"),
        ("a\n \u{3000}é\n  │", "a\n \u{3000}é\n  │"),
    ])
    func noiseInEveryShape(raw: String, shown: String) {
        #expect(OutputFilter.cleaned(raw) == shown)
    }

    /// As when a stream has stopped halfway through one.
    @Test(arguments: [
        ("done\u{1B}", "done\u{1B}"),
        ("\u{1B}[31", "\u{1B}[31"),
        ("\u{1B}[31\nx", "\u{1B}[31\nx"),
        ("\u{1B}]0;title\nnext", "\u{1B}]0;title\nnext"),
        ("\u{1B}]0;title\u{1B}[0mx", "\u{1B}]0;titlex"),
        ("\u{1B}\u{1B}[0m[0mx", "\u{1B}[0mx"),
    ])
    func anEscapeThatIsNotWholeStays(raw: String, shown: String) {
        #expect(OutputFilter.cleaned(raw) == shown)
    }

    // MARK: Bookkeeping

    @Test func aTurnsPlanUpdatesBecomeOneChip() throws {
        let updates = unfolded(claude).compactMap { if case .planUpdates(let cards) = $0 { cards } else { nil } }
        #expect(updates.map { $0.map(\.call.name) } == [["TaskCreate", "TaskCreate", "TaskUpdate", "TaskUpdate"]])
        // Codex repeats its goal with every token count; only its start and its end are updates.
        let goals = unfolded(codex).compactMap { if case .planUpdates(let cards) = $0 { cards } else { nil } }
        #expect(goals.map { $0.map { $0.result?.output } } == [["1. Read sources\n2. Run build\nactive", "1. Read sources\n2. Run build\ncomplete"]])
    }

    @Test func eachTurnHasItsOwnChipAndAFailedUpdateStaysVisible() {
        let end = TranscriptItem.turnEnd(id: "e", summary: TurnSummary(finalText: ""))
        let a = card("TodoWrite", id: "a", ""), b = card("TodoWrite", id: "b", ""), failed = card("TaskUpdate", id: "c", "no", isError: true)
        #expect(OutputFilter.entries([.tool(a), end, .tool(b), .tool(failed)])
                == [.planUpdates([a]), .item(end), .planUpdates([b]), .item(.tool(failed))])
    }

    @Test func aProposedPlanIsNotBookkeeping() {
        let plan = card("ExitPlanMode", "")
        #expect(OutputFilter.entries([.tool(plan)]) == [.item(.tool(plan))])
    }

    // MARK: Repeats

    @Test func consecutiveCallsOfOneToolFoldIntoAGroup() {
        let groups = unfolded(claude).compactMap { if case .toolGroup(let cards) = $0 { cards } else { nil } }
        #expect(groups.contains { $0.map(\.call.summary) == Self.sources })
        let parallel = unfolded(codex).compactMap { if case .toolGroup(let cards) = $0 { cards } else { nil } }
        #expect(parallel.map(\.count) == [4], "an approval card ends the run")
    }

    @Test func aDifferentToolOrAnyOtherRowEndsTheRun() {
        let r1 = card("Read", id: "1", ""), r2 = card("Read", id: "2", ""), bash = card("Bash", id: "3", "")
        let cat = card("Shell", id: "4", input: #"{"actions":["read"]}"#, ""), shell = card("Shell", id: "5", "")
        let text = TranscriptItem.assistant(id: "m", text: "hm", isStreaming: false)
        #expect(unfolded([.tool(r1), .tool(r2), .tool(bash)]) == [.toolGroup([r1, r2]), .item(.tool(bash))])
        #expect(OutputFilter.entries([.tool(r1), text, .tool(r2)]) == [.item(.tool(r1)), .item(text), .item(.tool(r2))])
        #expect(OutputFilter.entries([.tool(cat), .tool(shell)]) == [.item(.tool(cat)), .item(.tool(shell))])
    }

    // MARK: Raw

    @Test func rawShowsEveryRowAndEveryByte() throws {
        for items in [claude, codex] {
            #expect(OutputFilter.entries(items, raw: true) == items.map(TranscriptEntry.item))
            for card in tools(items) {
                #expect(OutputFilter.output(of: card, raw: true) == .text(card.result?.output ?? ""))
                #expect(OutputFilter.title(of: card, raw: true).name == card.call.name)
            }
            #expect(try noisy(items).result?.output.contains("\u{1B}[32mok") == true, "the stored event is untouched")
        }
    }

    @Test func noRowIsUnrecognized() {
        for items in [claude, codex] {
            #expect(!items.contains { if case .unknown = $0 { true } else { false } })
        }
    }
}

/// How a cost reads wherever one is shown.
@Suite struct CostTextTests {
    @Test(arguments: [
        (0, "$0.00"),
        (0.004, "under $0.01"),
        (0.0108, "$0.01"),
        (2.2386, "$2.24"),
        (1_234.5, "$1,234.50"),
    ])
    func aCostHasTwoDecimalsAndSomethingIsNeverNothing(usd: Double, shown: String) {
        #expect(OutputFilter.cost(usd, locale: Locale(identifier: "en_US")) == shown)
    }
}

/// A denied command is one line: the record of the refusal, not also the step that failed for it.
@Suite struct DeniedStepTests {
    private func step(_ id: String, failed: Bool? = true) -> TranscriptItem {
        .tool(ToolCard(call: ToolCall(id: id, name: "Bash", inputJSON: "{}", summary: "rm x"),
                       result: failed.map { ToolResult(output: "", isError: $0) }))
    }

    private func record(_ id: String, _ decision: ApprovalDecision = .deny, call: String?) -> TranscriptItem {
        .approval(ApprovalCard(approval: Approval(id: ApprovalID(id), tool: "Bash", summary: "rm x", call: call),
                               state: .decided(decision)))
    }

    private func shown(_ items: [TranscriptItem]) -> [String] { OutputFilter.entries(items).map(\.id) }

    @Test func aDeniedCallIsOnlyItsRecord() {
        #expect(shown([step("1"), record("p", call: "1")]) == ["approval-p"])
        #expect(shown([step("1", failed: nil), record("p", call: "1")]) == ["approval-p"])
    }

    @Test func anAllowedCallThatFailsKeepsItsStep() {
        #expect(shown([step("1"), record("p", .allowOnce, call: "1")]) == ["1", "approval-p"])
    }

    @Test func aDenialNeverHidesAnotherCallThatReadsTheSame() {
        #expect(shown([step("1"), record("p", .allowOnce, call: "1"), step("2"), record("q", call: "2")])
                == ["1", "approval-p", "approval-q"])
        #expect(shown([step("1"), record("p", call: nil)]) == ["1", "approval-p"])
    }

    @Test func aDeniedCallOfASubagentIsOnlyItsRecord() {
        func call(_ id: String, _ children: [ToolCard]) -> ToolCard {
            ToolCard(call: ToolCall(id: id, name: "Task", inputJSON: "{}", summary: "look"),
                     result: ToolResult(output: "", isError: false), children: children)
        }
        func denied(_ id: String) -> ToolCard {
            ToolCard(call: ToolCall(id: id, name: "Bash", inputJSON: "{}", summary: "rm x"),
                     result: ToolResult(output: "", isError: true))
        }
        let rows = [TranscriptItem.tool(call("a", [denied("1"), call("b", [denied("2"), denied("3")])])),
                    record("p", call: "1"), record("q", call: "2")]
        #expect(OutputFilter.entries(rows).first == .item(.tool(call("a", [call("b", [denied("3")])]))))
        #expect(TranscriptSearch.find("rm x", in: rows).map(\.target) == ["3", "approval-p", "approval-q"])
        #expect(OutputFilter.entries(rows, raw: true).first == .item(rows[0]))
    }

    @Test func rawOutputShowsBoth() {
        let items = [step("1"), record("p", call: "1")]
        #expect(OutputFilter.entries(items, raw: true) == items.map(TranscriptEntry.item))
    }

    @Test func findSkipsTheStepThatIsNotShown() {
        #expect(TranscriptSearch.find("rm x", in: [step("1"), record("p", call: "1")]).map(\.row) == ["approval-p"])
    }

    @Test(arguments: ["claude/approval-deny.jsonl", "codex/decline.jsonl"])
    func aCapturedDenialIsOneRow(path: String) throws {
        let text = try String(contentsOf: Fixture.claudeDir.appending(path: "../\(path)").standardized, encoding: .utf8)
        var claude = ClaudeEventParser(), codex = CodexEventParser()
        var transcript = Transcript()
        for line in text.split(separator: "\n").map(String.init) {
            let events = if let line = CodexLine(line), line.method != nil { codex.parse(line) } else { claude.parse(line: line) }
            for event in events {
                transcript.apply(event)
                if case .approvalRequested(let approval) = event {
                    #expect(approval.call != nil)
                    transcript.apply(.approvalResolved(id: approval.id, decision: .deny))
                }
            }
        }
        let rows = OutputFilter.entries(transcript.items)
        #expect(rows.count { if case .item(.approval) = $0 { true } else { false } } == 1)
        #expect(!rows.contains { if case .item(.tool(let card)) = $0 { card.result?.isError == true } else { false } })
    }
}
