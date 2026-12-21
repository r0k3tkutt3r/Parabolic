import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct AgentFilterTests {
    /// Fifty agents over five projects; every seventh waits on a permission.
    private func makeStore() throws -> AgentStore {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        for i in 0..<50 {
            let waiting: [AgentEvent] = i % 7 == 3
                ? [.status(.working), .approvalRequested(Approval(id: ApprovalID("a\(i)"), tool: "Bash", summary: "ls"))]
                : []
            // Replaying a turn still in flight would end it as cut short, so the request comes after.
            let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "project-\(i / 10)"),
                                          name: "Agent \(i)")
            waiting.forEach { agent.ingest($0) }
        }
        return store
    }

    private func names(_ store: AgentStore, _ filter: AgentFilter) -> [String] {
        store.workspaces.flatMap { store.agents(in: $0, matching: filter) }.map(\.record.name)
    }

    @Test func oneOfFiftyIsFoundByNameAndClearingBringsTheRestBack() throws {
        let store = try makeStore()
        let everyone = names(store, AgentFilter())
        let layout = store.layout
        #expect(names(store, AgentFilter(text: "agent 47")) == ["Agent 47"])
        #expect(names(store, AgentFilter(text: "  AGENT 47 ")) == ["Agent 47"])
        #expect(names(store, AgentFilter()) == everyone)
        #expect(everyone.count == 50)
        #expect(store.layout == layout, "filtering selects nothing")
    }

    @Test func aProjectNameFindsItsAgents() throws {
        let store = try makeStore()
        #expect(names(store, AgentFilter(text: "project-2")) == (20..<30).map { "Agent \($0)" })
        #expect(names(store, AgentFilter(text: "nothing like it")).isEmpty)
    }

    @Test func needsInputKeepsTheSidebarsOrder() throws {
        let store = try makeStore()
        let waiting = [3, 10, 17, 24, 31, 38, 45].map { "Agent \($0)" }
        #expect(names(store, AgentFilter(needsInputOnly: true)) == waiting)
        #expect(names(store, AgentFilter(text: "project-1", needsInputOnly: true)) == ["Agent 10", "Agent 17"])
        #expect(store.agentsNeedingInput == 7)
    }

    @Test func theNextRequestGoesInOrderAndDecidesNothing() throws {
        let store = try makeStore()
        var visited: [String] = []
        for _ in 0..<8 {
            store.showNextRequest()
            let agent = try #require(store.layout.focusedAgent.flatMap(store.session))
            #expect(agent.rowReveal?.row == agent.transcript.pendingRequests.first?.id)
            visited.append(agent.record.name)
        }
        #expect(visited == ["Agent 3", "Agent 10", "Agent 17", "Agent 24", "Agent 31", "Agent 38", "Agent 45", "Agent 3"])
        #expect(store.agentsNeedingInput == 7)
    }

    @Test func theNextRequestStartsFromTheFocusedAgent() throws {
        let store = try makeStore()
        let from = try #require(store.sessions.first { $0.record.name == "Agent 20" })
        store.arrange { $0.show(from.id) }
        store.showNextRequest()
        #expect(store.layout.focusedAgent.flatMap(store.session)?.record.name == "Agent 24")
    }

    @Test func severalRequestsOfOneAgentAreVisitedOneByOne() throws {
        let store = try makeStore()
        let agent = store.sessions[0]
        agent.ingest(.status(.working))
        agent.ingest(.approvalRequested(Approval(id: ApprovalID("x"), tool: "Bash", summary: "ls")))
        agent.ingest(.questionAsked(TranscriptParityTests.question))
        store.showNextRequest()
        let first = agent.rowReveal?.row
        store.showNextRequest()
        #expect(store.layout.focusedAgent == agent.id)
        #expect(agent.rowReveal?.row != first)
    }
}
