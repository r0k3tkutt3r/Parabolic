import Foundation
import Testing
@testable import ParabolicKit

@Suite struct TranscriptSearchTests {
    /// 2,000 messages: 1,000 user prompts and 1,000 replies, with a unique word in the first and last.
    private let long: [TranscriptItem] = (0..<2_000).map { i in
        let text = i == 0 ? "needleFirst start" : i == 1_999 ? "needleLast end" : "filler message \(i)"
        return i % 2 == 0 ? .user(id: "u\(i)", text: text, attachments: []) : .assistant(id: "a\(i)", text: text, isStreaming: false)
    }

    @Test func findsTheFirstAndLastOfTwoThousandMessages() async {
        let first = await TranscriptSearch.matches(in: long, for: "needleFirst")
        let last = await TranscriptSearch.matches(in: long, for: "needleLast")
        #expect(first == [SearchMatch(row: "u0", target: "u0")])
        #expect(last == [SearchMatch(row: "a1999", target: "a1999")])
        let all = await TranscriptSearch.matches(in: long, for: "message")
        #expect(all.count == 1_998)
    }

    @Test func ignoresCaseAndAccents() {
        let items: [TranscriptItem] = [.assistant(id: "a", text: "Résumé of the CAFÉ", isStreaming: false)]
        #expect(TranscriptSearch.find("resume", in: items).count == 1)
        #expect(TranscriptSearch.find("cafe", in: items).count == 1)
        #expect(TranscriptSearch.find("RÉSUMÉ", in: items).count == 1)
        #expect(TranscriptSearch.find("   ", in: items).isEmpty)
    }

    @Test func looksInEveryKindOfRowAYouCanRead() {
        let tool = ToolCard(call: ToolCall(id: "t", name: "Bash", inputJSON: "{}", summary: "swift test"),
                            result: ToolResult(output: "error: zebra not found", isError: true))
        let items: [TranscriptItem] = [
            .reasoning(id: "r", text: "considering the aardvark", isStreaming: false),
            .tool(tool),
            .failure(id: "f", message: "Claude exited (status 1): narwhal"),
            .plan(PlanCard(plan: ProposedPlan(id: "p", text: "# Plan\n1. feed the okapi", reply: .request))),
        ]
        #expect(TranscriptSearch.find("aardvark", in: items).map(\.row) == ["r"])
        #expect(TranscriptSearch.find("zebra", in: items).map(\.row) == ["t"])
        #expect(TranscriptSearch.find("swift test", in: items).map(\.row) == ["t"])
        #expect(TranscriptSearch.find("narwhal", in: items).map(\.row) == ["f"])
        #expect(TranscriptSearch.find("okapi", in: items).map(\.row) == ["proposed-plan-p"])
    }

    @Test func aMatchInASubagentsCallNamesThatCall() {
        let child = ToolCard(call: ToolCall(id: "child", name: "Read", inputJSON: "{}", summary: "deep/file.swift"),
                             result: ToolResult(output: "ok", isError: false))
        let parent = ToolCard(call: ToolCall(id: "parent", name: "Task", inputJSON: "{}", summary: "explore"),
                              result: ToolResult(output: "ok", isError: false), children: [child])
        #expect(TranscriptSearch.find("deep/file", in: [.tool(parent)]) == [SearchMatch(row: "parent", target: "child")])
    }

    @Test func findsCustomAnswersInRecordedQuestions() {
        let question = Question(id: ApprovalID("storage"), items: [
            Question.Item(id: "path", header: "Storage", prompt: "Where should the export go?",
                          options: [Question.Option(label: "Downloads")]),
        ])
        let transcript = Transcript(replaying: [
            .questionAsked(question),
            .questionResolved(id: question.id, answers: ["path": ["Roadmap archive"]]),
        ])

        #expect(TranscriptSearch.find("roadmap archive", in: transcript.items) == [
            SearchMatch(row: "question-storage", target: "question-storage"),
        ])
    }

    @Test func findsAnApprovalNoteApartFromItsCommand() {
        let approval = Approval(id: ApprovalID("export"), tool: "Shell", summary: "Run export", note: "Writes the monthly report")
        let recorded = ApprovalCard(approval: approval, state: .decided(.deny))

        #expect(TranscriptSearch.find("monthly report", in: [.approval(recorded)]) == [
            SearchMatch(row: "approval-export", target: "approval-export"),
        ])
    }
}

@MainActor @Suite struct TranscriptFindTests {
    private func found(_ ids: String...) -> [SearchMatch] { ids.map { SearchMatch(row: $0, target: $0) } }

    private func open(_ query: String = "q") -> TranscriptFind {
        let find = TranscriptFind()
        find.open()
        find.query = query
        return find
    }

    @Test func aNewSearchStartsAtTheNewestMatchAndCounts() {
        let find = open()
        find.apply(found("a", "b", "c"), for: "q")
        #expect(find.current?.row == "c")
        #expect(find.summary == "3 of 3")
        find.next()
        #expect(find.summary == "1 of 3")
        find.previous()
        #expect(find.summary == "3 of 3")
    }

    @Test func noMatchesSaysSo() {
        let find = open()
        find.apply([], for: "q")
        #expect(find.summary == "No results")
        find.next()
        #expect(find.current == nil)
        find.query = ""
        #expect(find.summary == "")
    }

    @Test func aChangedQueryStartsAtItsNewestMatch() {
        let find = open()
        find.apply(found("a", "b"), for: "q")
        let navigations = find.navigations

        find.query = "new"
        find.apply(found("b", "c"), for: "new")

        #expect(find.current?.row == "c")
        #expect(find.navigations == navigations + 1)
    }

    @Test func streamingOutputDoesNotMoveTheCurrentMatch() {
        let find = open()
        find.apply(found("a", "b", "c"), for: "q")
        find.previous()
        let navigations = find.navigations
        #expect(find.current?.row == "b")
        find.apply(found("a", "b", "c", "d"), for: "q")
        #expect(find.current?.row == "b")
        #expect(find.summary == "2 of 4")
        #expect(find.navigations == navigations)
    }

    @Test func theCurrentRowStaysCurrentWhenItsMatchingCallChanges() {
        let find = open()
        find.apply([SearchMatch(row: "task", target: "child")] + found("z"), for: "q")
        find.previous()
        let navigations = find.navigations
        find.apply([SearchMatch(row: "task", target: "task")] + found("z"), for: "q")
        #expect(find.current?.target == "task")
        #expect(find.navigations == navigations)
    }

    @Test func nothingIsSaidBeforeAQueryIsAnswered() {
        #expect(open().summary == "")
    }

    @Test func aRequestForTheKeyboardIsHandedOutOnce() {
        let find = TranscriptFind()
        #expect(!find.claimFocusRequest())
        find.open()
        #expect(find.claimFocusRequest())
        #expect(!find.claimFocusRequest())
        find.open()
        #expect(find.claimFocusRequest())
    }

    @Test func searchingTheRowsFillsInTheMatches() async throws {
        let find = open("two")
        find.search([.notice(id: "1", text: "one")])
        // Arrives while the first search runs: the newer rows are searched too.
        find.search([.notice(id: "1", text: "one"), .notice(id: "2", text: "two")])
        while find.current == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(find.current?.row == "2")
        #expect(find.summary == "1 of 1")
    }

    @Test func aResultForAnEarlierQueryIsDropped() {
        let find = open("new")
        find.apply(found("a"), for: "old")
        #expect(find.matches.isEmpty)
    }

    @Test func closingClearsTheMatchesButKeepsTheQuery() {
        let find = open()
        find.apply(found("a"), for: "q")
        find.close()
        #expect(find.matches.isEmpty && find.current == nil && !find.isOpen)
        #expect(find.query == "q")
    }
}
