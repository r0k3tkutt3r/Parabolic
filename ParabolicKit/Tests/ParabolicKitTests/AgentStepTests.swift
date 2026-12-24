import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct AgentStepTests {
    /// Agents named in creation order, which alternates projects, so the sidebar's order differs.
    private func makeStore(_ names: [String]) throws -> AgentStore {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        for (i, name) in names.enumerated() {
            _ = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "project-\(i % 2)"), name: name)
        }
        return store
    }

    private func focus(_ name: String, in store: AgentStore) throws {
        let agent = try #require(store.sessions.first { $0.record.name == name })
        store.arrange { $0.show(agent.id) }
    }

    private func walk(_ store: AgentStore, _ step: AgentStep, times: Int) -> [String] {
        (0..<times).map { _ in
            store.showAgent(step)
            return store.panelAgent?.record.name ?? ""
        }
    }

    @Test func nextAndPreviousFollowTheSidebarAndWrap() throws {
        let store = try makeStore(["a", "b", "c", "d"])
        defer { store.shutdown() }
        try focus("a", in: store)
        #expect(walk(store, .next, times: 4) == ["c", "b", "d", "a"])
        #expect(walk(store, .previous, times: 4) == ["d", "b", "c", "a"])
    }

    @Test func fromNoAgentTheyStartAtTheEnds() throws {
        let store = try makeStore(["a", "b", "c"])
        defer { store.shutdown() }
        store.arrange { $0.set(.newChat(folder: nil), in: $0.focusedID) }
        #expect(store.agent(.next).flatMap(store.session)?.record.name == "a")
        #expect(store.agent(.previous).flatMap(store.session)?.record.name == "b")
    }

    @Test func aLoneAgentHasNowhereToGoUnlessItIsNotFocused() throws {
        let store = try makeStore(["a"])
        defer { store.shutdown() }
        try focus("a", in: store)
        #expect(store.agent(.next) == nil && store.agent(.previous) == nil)
        store.arrange { $0.set(.newChat(folder: nil), in: $0.focusedID) }
        #expect(store.agent(.next) == store.sessions[0].id)
    }

    @Test func withNoAgentsThereIsNone() throws {
        let store = try makeStore([])
        defer { store.shutdown() }
        #expect(store.agent(.next) == nil && store.agent(.previous) == nil)
        store.showAgent(.next)
        #expect(store.panelAgent == nil)
    }

    @Test func aFilteredListIsAllTheyVisit() throws {
        let store = try makeStore(["keep 1", "b", "keep 2", "keep 3"])
        defer { store.shutdown() }
        store.sidebarFilter = AgentFilter(text: "keep")
        try focus("keep 1", in: store)
        #expect(walk(store, .next, times: 3) == ["keep 2", "keep 3", "keep 1"])
        // A focused agent the filter hides still marks the place.
        try focus("b", in: store)
        #expect(walk(store, .next, times: 1) == ["keep 3"])
        try focus("b", in: store)
        #expect(walk(store, .previous, times: 1) == ["keep 2"])
        store.sidebarFilter = AgentFilter(text: "nothing")
        #expect(store.agent(.next) == nil)
    }
}
