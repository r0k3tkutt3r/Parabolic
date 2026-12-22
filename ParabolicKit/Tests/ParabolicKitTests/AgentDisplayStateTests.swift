import Foundation
import Testing
@testable import ParabolicKit

@Suite struct AgentDisplayStateTests {
    private let permission = AgentEvent.approvalRequested(Approval(id: ApprovalID("a"), tool: "Bash", summary: "swift test"))
    private let done = AgentEvent.turnCompleted(TurnSummary(finalText: "Done."))

    private func state(_ events: [AgentEvent], unseen: Bool = false, until: Date? = nil) -> AgentDisplayState {
        AgentDisplayState(transcript: Transcript(replaying: events), hasUnseenResult: unseen, waitingUntil: until)
    }

    @Test func aWaitingAgentSaysWhatItWaitsFor() {
        let question = AgentEvent.questionAsked(TranscriptParityTests.question)
        let plan = AgentEvent.planProposed(ProposedPlan(id: "p", text: "# Plan", reply: .request))
        #expect(state([.status(.working), permission]).label == "Review permission")
        #expect(state([.status(.working), question]).label == "Answer question")
        #expect(state([.status(.working), plan]).label == "Review plan")
        #expect(state([.status(.working), question, permission, plan]).label == "3 requests · Answer question")
    }

    @Test func aRequestOutranksTheSpinnerAndAnUnseenResult() {
        #expect(state([done, .status(.working), permission], unseen: true) == .needs(.permission, count: 1))
        let resolved = [.status(.working), permission, .approvalResolved(id: ApprovalID("a"), decision: .deny)]
        #expect(state(resolved) == .working(.thinking))
    }

    @Test func anEndedTurnIsFinishedOnlyUntilItIsSeen() {
        #expect(state([done, .status(.idle)], unseen: true) == .finished)
        #expect(state([done, .status(.idle)]) == .idle)
        #expect(state([]) == .idle)
    }

    @Test func aFailedTurnNeverReadsAsFinished() {
        let failed: [AgentEvent] = [.turnFailed("Rate limited\nretry in 5s"), .status(.idle)]
        #expect(state(failed, unseen: true) == .failed(cause: "Rate limited"))
        #expect(state(failed, unseen: true).label == "Failed: Rate limited")
        #expect(state(failed) == .failed(cause: "Rate limited"), "seeing it doesn't fix it")
        #expect(state(failed + [.notice("Waiting.")]) == .failed(cause: "Rate limited"))
        #expect(state([.status(.error)], unseen: true) == .failed(cause: nil))
    }

    @Test func theNextMessagePutsAFailureBehind() {
        let again: [AgentEvent] = [.turnFailed("No"), .status(.idle), .userMessage(id: "u", text: "again")]
        #expect(state(again) == .idle)
        #expect(state(again + [.status(.working)]) == .working(.thinking))
    }

    @Test func aStoppedTurnIsIdle() {
        let stopped: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "Half", interrupted: true)), .status(.idle)]
        #expect(state(stopped, unseen: true) == .idle)
    }

    @Test func aWaitForAResetNamesIt() {
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let waiting = state([.limitReached("Out"), .status(.waitingForReset)], until: until)
        #expect(waiting == .waitingForReset(until: until))
        #expect(waiting.label.hasPrefix("Waiting for reset, "))
        #expect(state([.status(.waitingForReset)]).label == "Waiting for reset")
    }

    @Test func aLongCauseIsClamped() {
        let cause = state([.turnFailed(String(repeating: "x", count: 200))]).label
        #expect(cause.count == "Failed: ".count + AgentDisplayState.maxCauseLength)
        #expect(cause.hasSuffix("…"))
    }

    @Test func everyStateHasItsOwnSymbol() {
        let states: [AgentDisplayState] = [
            .idle, .working(.thinking), .needs(.permission, count: 1), .needs(.question, count: 1),
            .needs(.plan, count: 1), .finished, .failed(cause: nil), .waitingForReset(until: nil),
            .readyToContinue,
        ]
        #expect(Set(states.map(\.symbol)).count == states.count)
    }
}
