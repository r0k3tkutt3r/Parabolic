import Testing
@testable import ParabolicKit

@Suite struct AgentAlertTests {
    private let id = AgentID()

    private func alert(_ event: AgentEvent) -> AgentAlert? {
        AgentAlert(event: event, agentID: id, agentName: "Claude 1", folder: "scratch")
    }

    private func finished(_ text: String) -> AgentAlert? { alert(.turnCompleted(TurnSummary(finalText: text))) }

    @Test func aFinishedTurnShowsTheFirstLineOfItsFinalMessage() {
        let result = finished("Renamed the helper.\n\nTouched three files.")
        #expect(result?.kind == .finished)
        #expect(result?.title == "Claude 1")
        #expect(result?.agentID == id)
        #expect(result?.folder == "scratch")
        #expect(result?.body == "Finished: Renamed the helper.")
    }

    @Test func blankLinesBeforeTheFirstLineAreSkipped() {
        #expect(finished("\n  \n\t Done.  \nMore")?.body == "Finished: Done.")
    }

    @Test func anInterruptedTurnIsStoppedNotFinished() {
        let result = alert(.turnCompleted(TurnSummary(finalText: "Half a plan", interrupted: true)))
        #expect(result?.kind == .failed)
        #expect(result?.body == "Stopped")
    }

    @Test func codeFenceLinesAreSkipped() {
        #expect(finished("```swift\nlet x = 1\n```")?.body == "Finished: let x = 1")
    }

    @Test func markdownMarkersAreStripped() {
        #expect(finished("## All green")?.body == "Finished: All green")
        #expect(finished("- **Fixed** the race")?.body == "Finished: Fixed the race")
        #expect(finished("> **Quoted**")?.body == "Finished: Quoted")
        #expect(finished("* Item")?.body == "Finished: Item")
        #expect(finished("*emphasis* stays")?.body == "Finished: *emphasis* stays")
    }

    @Test func aLineOfOnlyMarkersIsSkipped() {
        #expect(finished("---\nReal text")?.body == "Finished: Real text")
    }

    @Test func anEmptyFinalMessageFallsBack() {
        #expect(finished("")?.body == "Finished")
        #expect(finished(" \n ## ")?.body == "Finished")
    }

    @Test func aFailedTurnShowsTheFirstLineOfItsMessage() {
        let result = alert(.turnFailed("Rate limited\nretry in 5s"))
        #expect(result?.kind == .failed)
        #expect(result?.body == "Stopped: Rate limited")
        #expect(alert(.turnFailed("  "))?.body == "Stopped")
    }

    @Test func anApprovalShowsWhatItAsksFor() {
        let approval = Approval(id: ApprovalID("a"), tool: "Bash", summary: "rm -rf build")
        let result = alert(.approvalRequested(approval))
        #expect(result?.kind == .approval)
        #expect(result?.body == "Needs approval: rm -rf build")
        let bare = Approval(id: ApprovalID("b"), tool: "Bash", summary: "")
        #expect(alert(.approvalRequested(bare))?.body == "Needs approval: Bash")
    }

    @Test func aLongBodyIsClampedWithAnEllipsis() throws {
        let body = try #require(finished(String(repeating: "a", count: 500))?.body)
        #expect(body.count == 120)
        #expect(body.hasPrefix("Finished: a"))
        #expect(body.hasSuffix("…"))
        let exact = "Finished: " + String(repeating: "b", count: 110)
        #expect(finished(String(repeating: "b", count: 110))?.body == exact)
    }

    @Test func otherEventsNeverAlert() {
        let events: [AgentEvent] = [
            .sessionStarted(SessionRef(id: "s"), model: "m"),
            .userMessage(id: "u", text: "hi"),
            .assistantMessage(id: "a", text: "hello"),
            .approvalResolved(id: ApprovalID("a"), decision: .allowOnce),
            .status(.idle),
            .unknown(type: "x", raw: "{}"),
        ]
        for event in events { #expect(alert(event) == nil) }
    }
}
