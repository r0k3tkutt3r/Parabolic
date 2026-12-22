import Testing
@testable import ParabolicKit

/// Which steps of a turn fold into one row, and what that row says.
@Suite struct StepRunTests {
    private func call(_ id: String, _ name: String = "Bash", input: String = "{}", output: String? = "ok",
                      failed: Bool = false, children: [ToolCard] = []) -> ToolCard {
        ToolCard(call: ToolCall(id: id, name: name, inputJSON: input, summary: id),
                 result: output.map { ToolResult(output: $0, isError: failed) }, children: children)
    }

    private func edit(_ id: String, _ path: String) -> ToolCard {
        call(id, "Edit", input: #"{"file_path":"\#(path)"}"#)
    }

    private func items(_ cards: [ToolCard]) -> [TranscriptItem] { cards.map(TranscriptItem.tool) }

    private func runs(_ entries: [TranscriptEntry]) -> [StepRun] {
        entries.compactMap { if case .steps(let run) = $0 { run } else { nil } }
    }

    private let names = ["Bash", "Read", "Edit", "Grep"]

    /// Twenty finished steps of mixed tools, two of them edits of different files.
    private var twentySteps: [ToolCard] {
        (1...20).map { i in
            switch i {
            case 7: edit("s\(i)", "a.swift")
            case 13: edit("s\(i)", "b.swift")
            default: call("s\(i)", names[i % 2 == 0 ? 0 : 3])
            }
        }
    }

    @Test func aTwentyStepTurnBecomesOneLineBetweenThePromptAndTheAnswer() throws {
        let prompt = TranscriptItem.user(id: "u", text: "go", attachments: [])
        let answer = TranscriptItem.assistant(id: "a", text: "done", isStreaming: false)
        let entries = OutputFilter.entries([prompt] + items(twentySteps) + [answer])
        #expect(entries.map(\.id) == ["u", "steps-s1", "a"])
        #expect(try #require(runs(entries).first).summary == "20 steps · 2 files changed")
    }

    @Test func aFailureInTheMiddleStaysInView() {
        var cards = twentySteps
        cards[9] = call("s10", output: "boom", failed: true)
        let entries = OutputFilter.entries(items(cards))
        #expect(entries.map(\.id) == ["steps-s1", "s10", "steps-s11"])
        #expect(entries[1] == .item(.tool(cards[9])))
    }

    @Test func theRunningStepStaysOutside() {
        let running = call("r", "Grep", output: nil)
        let entries = OutputFilter.entries(items([call("1"), call("2", "Read"), call("3", "Grep"), running]))
        #expect(entries.map(\.id) == ["steps-1", "r"])
    }

    @Test func aGroupKeepsItsIdentityAsStepsJoinIt() {
        let first = [call("1"), call("2", "Read"), call("3", "Read")]
        let next = call("4", "Read", output: nil)
        let before = OutputFilter.entries(items(first))
        // A call of the same tool as the last one is running: it doesn't pull the others back out.
        let during = OutputFilter.entries(items(first + [next]))
        let after = OutputFilter.entries(items(first + [call("4", "Read")]))
        #expect(before.map(\.id) == ["steps-1"])
        #expect(during.map(\.id) == ["steps-1", "4"])
        #expect(after.map(\.id) == ["steps-1"])
        #expect(runs(after).first?.summary == "4 steps")
    }

    @Test func aChecklistUpdateStillRunningDoesNotBreakTheGroup() {
        let todo = call("t", "TodoWrite"), update = call("u", "TaskUpdate", output: nil)
        let entries = OutputFilter.entries(items([todo, call("1"), call("2", "Read"), call("3"), update]))
        #expect(entries.map(\.id) == ["steps-plan-t"])
        #expect(runs(entries).first?.stepCount == 3, "bookkeeping isn't a step")
    }

    @Test func prosePendingRequestsAndTurnEndsAreNeverFoldedOrCrossed() {
        let approval = TranscriptItem.approval(ApprovalCard(approval: Approval(id: ApprovalID("p"), tool: "Bash", summary: "rm")))
        let end = TranscriptItem.turnEnd(id: "e", summary: TurnSummary(finalText: ""))
        let entries = OutputFilter.entries(items([call("1"), call("2", "Read")]) + [approval]
                                           + items([call("3"), call("4", "Read")]) + [end]
                                           + items([call("5"), call("6", "Read"), call("7")]))
        #expect(entries.map(\.id) == ["1", "2", "approval-p", "3", "4", "e", "steps-5"])
    }

    private func approval(_ id: String, _ state: ApprovalCard.State) -> TranscriptItem {
        .approval(ApprovalCard(approval: Approval(id: ApprovalID(id), tool: "Bash", summary: "touch \(id)"), state: state))
    }

    @Test func anAllowedApprovalStaysInsideTheGroupAndIsFoundThere() throws {
        let items = [.tool(call("1")), approval("p", .decided(.allowOnce)), .tool(call("2", "Read")),
                     approval("q", .decided(.allowForSession)), .tool(call("3", "Grep"))]
        let entries = OutputFilter.entries(items)
        #expect(entries.map(\.id) == ["steps-1"])
        let run = try #require(runs(entries).first)
        #expect(run.summary == "3 steps", "an approval isn't a step")
        #expect(run.entries.map(\.id) == ["1", "approval-p", "2", "approval-q", "3"])
        #expect(run.contains(card: "approval-q") && entries[0].contains(item: "approval-p"))
    }

    @Test func aDeniedOrLapsedApprovalStaysInView() {
        for state in [ApprovalCard.State.decided(.deny), .expired] {
            let items = items([call("1"), call("2", "Read"), call("3", "Grep")]) + [approval("p", state)]
            #expect(OutputFilter.entries(items).map(\.id) == ["steps-1", "approval-p"])
        }
    }

    @Test func approvalsDoNotMakeTwoStepsAGroup() {
        let items = [.tool(call("1")), approval("p", .decided(.allowOnce)), .tool(call("2", "Read"))]
        #expect(OutputFilter.entries(items).map(\.id) == ["1", "approval-p", "2"])
    }

    @Test func shortRunsAndARunThatIsOneRowAlreadyStayAsTheyAre() {
        #expect(runs(OutputFilter.entries(items([call("1"), call("2", "Read")]))).isEmpty)
        #expect(OutputFilter.entries(items([call("1"), call("2"), call("3")])).map(\.id) == ["1"], "one ×3 row")
    }

    @Test func aSubagentWithAFailedCallStaysOutside() {
        let task = call("task", "Task", children: [call("c", failed: true)])
        let entries = OutputFilter.entries(items([call("1"), call("2", "Read"), call("3", "Grep"), task]))
        #expect(entries.map(\.id) == ["steps-1", "task"])
    }

    @Test func rawModeGroupsNothing() {
        let all = items(twentySteps)
        #expect(OutputFilter.entries(all, raw: true) == all.map(TranscriptEntry.item))
    }

    @Test func theSameFileEditedTwiceCountsOnce() {
        let entries = OutputFilter.entries(items([edit("1", "a.swift"), call("2"), edit("3", "a.swift")]))
        #expect(runs(entries).first?.summary == "3 steps · 1 file changed")
    }

    @Test func aGroupKnowsWhatItHolds() throws {
        let child = call("child")
        let task = call("task", "Task", children: [child])
        let entries = OutputFilter.entries(items([call("1"), task, call("3", "Read")]))
        let run = try #require(runs(entries).first)
        #expect(run.contains(card: "child") && run.contains(card: "1"))
        #expect(entries[0].contains(item: "task"))
        #expect(!entries[0].contains(item: "nothing"))
    }
}
