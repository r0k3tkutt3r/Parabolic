import Foundation
import Testing
@testable import ParabolicKit

/// Every way out of the tree, and what must stay as it was.
@MainActor @Suite struct AgentTreeNavigationTests {
    private let folder = URL(filePath: "/tmp", directoryHint: .isDirectory)

    private func makeStore() throws -> AgentStore {
        AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses().make)
    }

    private func agents(_ count: Int, in store: AgentStore) -> [AgentSession] {
        (0..<count).map { _ in store.createAgent(harness: .claude, model: "haiku", folder: folder) }
    }

    /// The first two side by side, the first focused.
    private func split(_ store: AgentStore, _ first: AgentSession, _ second: AgentSession) {
        store.arrange { $0.show(first.id) }
        store.arrange { $0.split(.row, content: .agent(second.id)) }
        store.arrange { $0.show(first.id) }
    }

    @Test func anAgentsDotFocusesThePaneItAlreadyHas() throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        split(store, all[0], all[1])
        let panes = store.layout.panes
        store.toggleTree()
        store.open(.agent(all[1].id))
        #expect(!store.isTreeOpen)
        #expect(store.layout.panes == panes)
        #expect(store.layout.focusedAgent == all[1].id)
    }

    @Test func withEveryPaneInUseADotTakesTheFocusedOne() throws {
        let store = try makeStore()
        let all = agents(PaneLayout.maxPanes + 1, in: store)
        store.arrange { $0.show(all[0].id) }
        for agent in all[1..<PaneLayout.maxPanes] { store.arrange { $0.split(.row, content: .agent(agent.id)) } }
        try #require(!store.layout.canSplit)
        let focused = store.layout.focusedID, last = all[PaneLayout.maxPanes]
        store.toggleTree()
        store.open(.agent(last.id))
        #expect(!store.isTreeOpen)
        #expect(store.layout.panes.count == PaneLayout.maxPanes)
        #expect(store.layout.focusedID == focused)
        #expect(store.layout.focusedAgent == last.id)
    }

    @Test func theDotOfARemovedAgentLeavesEverythingAsItIs() throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        store.arrange { $0.show(all[0].id) }
        store.toggleTree()
        store.removeAgent(all[1].id)
        let layout = store.layout
        for dot: AgentTreeNode.ID in [.agent(all[1].id), .subagent(owner: all[1].id, call: "call"), .earlier(owner: all[1].id, parent: nil)] {
            store.open(dot)
        }
        store.pick(all[1].id)
        #expect(store.isTreeOpen)
        #expect(store.layout == layout)
    }

    @Test func aSubagentsDotRevealsTheCardThatHoldsIt() throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        store.arrange { $0.show(all[0].id) }
        let owner = all[1]
        owner.ingest(.subagent(Subagent(id: "top", title: "Look")))
        owner.ingest(.subagent(Subagent(id: "middle", parentID: "top", title: "Read")))
        owner.ingest(.subagent(Subagent(id: "bottom", parentID: "middle", title: "Count")))
        for call in ["top", "bottom"] {
            store.toggleTree()
            owner.reveal(row: "elsewhere")
            store.open(.subagent(owner: owner.id, call: call))
            #expect(!store.isTreeOpen)
            #expect(store.layout.focusedAgent == owner.id)
            #expect(owner.rowReveal?.row == "top")
        }
    }

    @Test func aWaitingSubagentsDotRevealsWhatItAsks() throws {
        let store = try makeStore()
        let owner = agents(1, in: store)[0]
        let (asks, works) = (Subagent(id: "asks", title: "Write"), Subagent(id: "works", title: "Read"))
        let approval = Approval(id: ApprovalID("p"), tool: "Bash", summary: "touch x", subagent: asks.id)
        for event in [AgentEvent.status(.working), .subagent(asks), .subagent(works), .approvalRequested(approval)] { owner.ingest(event) }
        store.open(.subagent(owner: owner.id, call: works.id))
        #expect(owner.rowReveal?.row == works.id)
        store.open(.subagent(owner: owner.id, call: asks.id))
        #expect(owner.rowReveal?.row == ApprovalCard(approval: approval).id)
        owner.respond(to: approval.id, .deny)
        store.open(.subagent(owner: owner.id, call: asks.id))
        #expect(owner.rowReveal?.row == asks.id)
    }

    @Test(.timeLimit(.minutes(1))) func subagentsThatNameEachOtherAsParentStillOpen() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        agent.ingest(.subagent(Subagent(id: "a", parentID: "b", title: "A")))
        agent.ingest(.subagent(Subagent(id: "b", parentID: "a", title: "B")))
        store.toggleTree()
        store.open(.subagent(owner: agent.id, call: "a"))
        #expect(!store.isTreeOpen)
        #expect(agent.rowReveal != nil)
    }

    @Test func aFoldedDotGoesToItsOwnerWithoutScrolling() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        store.toggleTree()
        store.open(.earlier(owner: agent.id, parent: "call"))
        #expect(!store.isTreeOpen)
        #expect(store.layout.focusedAgent == agent.id)
        #expect(agent.rowReveal == nil)
    }

    @Test func pickingTheAgentThatAlreadyHasTheFocusLeavesTheTree() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        store.arrange { $0.show(agent.id) }
        store.toggleTree()
        store.pick(agent.id)
        #expect(!store.isTreeOpen)
    }

    @Test func askingForARequestLeavesTheTree() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        store.arrange { $0.show(agent.id) }
        agent.ingest(.approvalRequested(Approval(id: ApprovalID("1"), tool: "Bash", summary: "ls")))
        for ask in [{ store.showRequest(of: agent.id) }, { store.showNextRequest() }] {
            store.toggleTree()
            ask()
            #expect(!store.isTreeOpen)
        }
    }

    @Test func leavingForOneAgentKeepsWhatAnotherHasNotBeenSeenToFinish() throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        split(store, all[0], all[1])
        store.toggleTree()
        all[0].ingest(.turnCompleted(TurnSummary(finalText: "done")))
        all[1].ingest(.turnCompleted(TurnSummary(finalText: "done")))
        store.pick(all[1].id)
        #expect(all[0].hasUnseenResult)
        #expect(!all[1].hasUnseenResult)
    }

    @Test func anAgentOpeningAPaneLeavesTheTreeUp() async throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        store.arrange { $0.show(all[0].id) }
        store.toggleTree()
        _ = try await store.perform(.openAgent(all[1].record.name), for: all[0].id)
        #expect(store.layout.shows(.agent(all[1].id)))
        #expect(store.isTreeOpen)
    }

    @Test func anAgentOpeningAPaneUnderTheTreeMarksNothingSeen() async throws {
        let store = try makeStore()
        let all = agents(2, in: store)
        store.arrange { $0.show(all[0].id) }
        store.toggleTree()
        for agent in all { agent.ingest(.turnCompleted(TurnSummary(finalText: "done"))) }
        _ = try await store.perform(.openAgent(all[1].record.name), for: all[0].id)
        #expect(all.map(\.hasUnseenResult) == [true, true])
    }

    /// The transcript of an agent without a pane is made only after its row was asked for.
    @Test func aRowAskedForIsShownOnceEvenByATranscriptMadeLater() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        #expect(agent.takeReveal() == nil)
        agent.reveal(row: "card")
        #expect(agent.takeReveal()?.row == "card")
        #expect(agent.takeReveal() == nil, "a transcript opened later stays at its end")
        agent.reveal(row: "card")
        #expect(agent.takeReveal()?.row == "card", "asking again is a new request")
    }

    @Test func aRequestStillWaitingIsShownByEveryNewTranscript() throws {
        let store = try makeStore()
        let agent = agents(1, in: store)[0]
        agent.ingest(.approvalRequested(Approval(id: ApprovalID("1"), tool: "Bash", summary: "ls")))
        store.showRequest(of: agent.id)
        let row = try #require(agent.transcript.pendingRequests.first?.id)
        #expect([agent.takeReveal()?.row, agent.takeReveal()?.row] == [row, row])
        agent.ingest(.approvalResolved(id: ApprovalID("1"), decision: .deny))
        #expect(agent.takeReveal() == nil)
    }

    @Test func theTreeHidingTheSidePanelDoesNotCloseIt() throws {
        let store = try makeStore()
        store.show(.changes)
        store.toggleTree()
        store.sidePanelColumnMoved(isPresented: false, yields: false)
        #expect(store.shownPanel == .changes)
        store.toggleTree()
        store.sidePanelColumnMoved(isPresented: false, yields: true)
        #expect(store.shownPanel == .changes, "nor does hiding it to make room")
        store.sidePanelColumnMoved(isPresented: false, yields: false)
        #expect(store.shownPanel == nil)
    }

    @Test func theColumnAppearingOpensThePanelOnlyOutsideTheTree() throws {
        let store = try makeStore()
        store.toggleTree()
        store.sidePanelColumnMoved(isPresented: true, yields: false)
        #expect(store.shownPanel == nil)
        store.toggleTree()
        store.sidePanelColumnMoved(isPresented: true, yields: false)
        #expect(store.shownPanel == .changes)
    }
}
