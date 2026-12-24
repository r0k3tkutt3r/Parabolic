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
        #expect(state([.status(.working), permission]).label == "Needs permission")
        #expect(state([.status(.working), question]).label == "Needs an answer")
        #expect(state([.status(.working), plan]).label == "Plan needs review")
        #expect(state([.status(.working), question, permission, plan]).label == "Needs an answer · 3 requests")
        let second = AgentEvent.approvalRequested(Approval(id: ApprovalID("b"), tool: "Bash", summary: "ls"))
        let third = AgentEvent.approvalRequested(Approval(id: ApprovalID("c"), tool: "Bash", summary: "pwd"))
        #expect(state([.status(.working), permission, second, third]).label == "Needs permission · 3 requests")
    }

    @Test func aRequestOutranksTheSpinnerAndAnUnseenResult() {
        #expect(state([done, .status(.working), permission], unseen: true) == .needs(.permission, count: 1))
        let resolved = [.status(.working), permission, .approvalResolved(id: ApprovalID("a"), decision: .deny)]
        #expect(state(resolved) == .working(.thinking))
    }

    @Test func anEndedTurnStaysFinishedAfterItIsSeen() {
        #expect(state([done, .status(.idle)], unseen: true) == .finished(isUnseen: true))
        #expect(state([done, .status(.idle)]) == .finished(isUnseen: false))
        #expect(state([done, .status(.idle)]).label == "Finished")
    }

    @Test func aConversationWithNoTurnIsReady() {
        #expect(state([]) == .ready)
        #expect(state([]).label == "Ready")
        #expect(state([done, .status(.idle), .cleared]) == .ready)
    }

    @Test func aMessageAnsweredInPlaceKeepsHowTheLastTurnEnded() {
        let answered: [AgentEvent] = [.userMessage(id: "u", text: "/status"), .notice("Idle.")]
        #expect(state([done, .status(.idle)] + answered) == .finished(isUnseen: false))
        #expect(state(answered) == .ready)
    }

    @Test func aFailedTurnNeverReadsAsFinished() {
        let failed: [AgentEvent] = [.turnFailed("Rate limited\nretry in 5s"), .status(.idle)]
        #expect(state(failed, unseen: true) == .failed(cause: "Rate limited"))
        #expect(state(failed, unseen: true).label == "Error: Rate limited")
        #expect(state(failed) == .failed(cause: "Rate limited"), "seeing it doesn't fix it")
        #expect(state(failed + [.notice("Waiting.")]) == .failed(cause: "Rate limited"))
        #expect(state([.status(.error)], unseen: true) == .failed(cause: nil))
    }

    @Test func theNextMessagePutsAFailureBehind() {
        let again: [AgentEvent] = [.turnFailed("No"), .status(.idle), .userMessage(id: "u", text: "again")]
        #expect(state(again) == .ready)
        #expect(state(again + [.status(.working)]) == .working(.thinking))
    }

    @Test func aStoppedTurnSaysSo() {
        let stopped: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "Half", interrupted: true)), .status(.idle)]
        #expect(state(stopped, unseen: true) == .stopped)
        #expect(state(stopped).label == "Stopped")
    }

    @Test func aWorkingAgentNamesTheStep() {
        let steps: [(AgentActivity, String)] = [
            (.thinking, "Thinking…"), (.reasoning, "Reasoning…"), (.writing, "Writing…"),
            (.tool(.reading), "Reading a file…"), (.tool(.searching), "Searching files…"),
            (.tool(.browsing), "Searching the web…"), (.tool(.editing), "Editing a file…"),
            (.tool(.running), "Running a command…"), (.tool(.delegating), "Running a subagent…"),
            (.tool(.planning), "Planning…"), (.tool(.compacting), "Compacting…"), (.tool(.other), "Using a tool…"),
        ]
        for (activity, label) in steps {
            #expect(AgentDisplayState.working(activity).label == label)
        }
    }

    @Test func aWaitForAResetNamesIt() {
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let waiting = state([.limitReached("Out"), .status(.waitingForReset)], until: until)
        #expect(waiting == .waitingForReset(until: until))
        #expect(waiting.label.hasPrefix("Waiting for reset, "))
        #expect(state([.status(.waitingForReset)]).label == "Waiting for reset")
        let held = AgentDisplayState(transcript: Transcript(replaying: [.status(.waitingForReset)]), canContinue: true)
        #expect(held == .readyToContinue)
        #expect(held.label == "Continue?")
    }

    @Test func aLongCauseIsClamped() {
        let long = String(repeating: "x", count: 200)
        let failed = state([.turnFailed(long)])
        #expect(failed.label.count == "Error: ".count + AgentDisplayState.maxCauseLength)
        #expect(failed.label.hasSuffix("…"))
        #expect(failed.fullLabel == "Error: \(long)")
    }

    @MainActor @Test func stoppedAndReadyOutliveARelaunch() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        func agent(_ events: [AgentEvent]) -> AgentSession {
            store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), replaying: events)
        }
        let asked = AgentEvent.userMessage(id: "u", text: "go")
        let stopped = agent([asked, .turnCompleted(TurnSummary(finalText: "", interrupted: true))])
        let cleared = agent([asked, done])
        cleared.clear()

        let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(reopened.session(stopped.id)?.displayState() == .stopped)
        #expect(reopened.session(cleared.id)?.displayState() == .ready)
    }

    @MainActor @Test func seeingAFinishedAgentClearsItsDotAndKeepsTheWord() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let watched = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let background = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        store.arrange { $0.show(watched.id) }
        background.ingest(done)
        #expect(background.hasUnreadDot && background.displayState() == .finished(isUnseen: true))

        store.arrange { $0.show(background.id) }
        #expect(!background.hasUnreadDot)
        #expect(background.displayState().label == "Finished")
    }

    @MainActor @Test func theTooltipGivesTheWholeStatusThenTheLastPrompt() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        func agent(_ events: [AgentEvent]) -> AgentSession {
            store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), replaying: events)
        }
        #expect(agent([]).statusTooltip == "Ready\nhaiku · no messages yet")

        let cause = String(repeating: "x", count: 200)
        let failed = agent([.userMessage(id: "a", text: "first"), done,
                            .userMessage(id: "b", text: "second"), .turnFailed(cause)])
        #expect(failed.statusTooltip == "Error: \(cause)\nsecond")

        let pasted = agent([.userMessage(id: "u", text: String(repeating: "y", count: 2000))])
        let prompt = pasted.statusTooltip.split(separator: "\n").last ?? ""
        #expect(prompt.count == AgentSession.maxTooltipPromptLength && prompt.hasSuffix("…"))
    }

    @Test func aRowSaysWhatItsAgentWasAsked() {
        let asked = "Fix the race"
        let words: [AgentDisplayState] = [
            .working(.thinking), .needs(.permission, count: 1), .needs(.question, count: 2),
            .needs(.plan, count: 1), .readyToContinue, .waitingForReset(until: nil),
            .failed(cause: "Rate limited"), .failed(cause: nil),
        ]
        for state in words { #expect(state.rowText(request: asked) == state.label) }
        #expect(AgentDisplayState.finished(isUnseen: true).rowText(request: asked) == "Finished · Fix the race")
        #expect(AgentDisplayState.finished(isUnseen: false).rowText(request: asked) == asked)
        #expect(AgentDisplayState.stopped.rowText(request: asked) == "Stopped · Fix the race")
        #expect(AgentDisplayState.ready.rowText(request: asked) == asked)
    }

    @Test func aRowPutsARequestOfSeveralLinesOnOne() {
        let pasted = "Fix the race\r\n\n  in the store\n"
        #expect(AgentDisplayState.finished(isUnseen: false).rowText(request: pasted) == "Fix the race in the store")
    }

    @Test func aRowWithNoRequestKeepsTheStatesWord() {
        #expect(AgentDisplayState.ready.rowText(request: nil) == "Ready")
        #expect(AgentDisplayState.finished(isUnseen: true).rowText(request: nil) == "Finished")
        #expect(AgentDisplayState.finished(isUnseen: false).rowText(request: " \n ") == "Finished")
        #expect(AgentDisplayState.stopped.rowText(request: nil) == "Stopped")
    }

    @Test func aRowIsSpokenWithItsNameStateAndRequest() {
        let seen = AgentDisplayState.finished(isUnseen: false)
        #expect(seen.spokenRow(name: "Claude 4", request: "Fix\nit") == "Claude 4, Finished, Fix it")
        #expect(AgentDisplayState.ready.spokenRow(name: "Claude 4", request: nil) == "Claude 4, Ready")
        #expect(AgentDisplayState.finished(isUnseen: true).spokenRow(name: "A", request: "go", isUnread: true)
                == "A, Finished, unread, go")
    }

    @MainActor @Test func theLastRequestIsTheNewestMessageWithWords() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        #expect(agent.lastRequest == nil)
        agent.ingest(.userMessage(id: "a", text: "first"))
        agent.ingest(.userMessage(id: "b", text: "second"))
        agent.ingest(.userMessage(id: "c", text: ""))
        #expect(agent.lastRequest == "second")
    }

    @Test func aKnownFailureReadsAsItsTitleAndAnUnknownOneAsItsFirstLine() {
        let known = state([.turnFailed("Claude exited (status 1):\nfetch failed"), .status(.idle)])
        #expect(known.label == "Couldn't reach the service")
        #expect(known.fullLabel == "Couldn't reach the service")
        let unknown = state([.turnFailed("Codex rejected turn/start: bad request\nmore"), .status(.idle)])
        #expect(unknown.label == "Error: Codex rejected turn/start: bad request")
    }

    @Test func everyStateHasItsOwnSymbol() {
        let states: [AgentDisplayState] = [
            .ready, .working(.thinking), .needs(.permission, count: 1), .needs(.question, count: 1),
            .needs(.plan, count: 1), .finished(isUnseen: true), .stopped, .failed(cause: nil),
            .waitingForReset(until: nil), .readyToContinue,
        ]
        #expect(Set(states.map(\.symbol)).count == states.count)
    }
}
