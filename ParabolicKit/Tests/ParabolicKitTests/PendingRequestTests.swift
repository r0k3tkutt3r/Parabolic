import Testing
@testable import ParabolicKit

@Suite struct PendingRequestTests {
    @Test func listsWhatHoldsTheTurnOldestFirst() {
        var t = Transcript(replaying: [
            .status(.working),
            .approvalRequested(Approval(id: ApprovalID("a"), tool: "Bash", summary: "swift test")),
            .questionAsked(TranscriptParityTests.question),
            .planProposed(ProposedPlan(id: "p", text: "# Plan", reply: .request)),
        ])
        #expect(t.pendingRequests.map(\.kind) == [.permission, .question, .plan])
        #expect(t.pendingRequests.map(\.id) == t.items.map(\.id))
        t.apply(.approvalResolved(id: ApprovalID("a"), decision: .deny))
        #expect(t.pendingRequests.map(\.kind) == [.question, .plan])
    }

    @Test func aPlanProposedAsTheTurnEndedHoldsNothing() {
        let t = Transcript(replaying: [.planProposed(ProposedPlan(id: "p", text: "# Plan", reply: .message("Go")))])
        #expect(t.pendingRequests.isEmpty)
    }
}
