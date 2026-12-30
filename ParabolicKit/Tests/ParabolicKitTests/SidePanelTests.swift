import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct SidePanelTests {
    private func makeStore() throws -> (AgentStore, AgentSession, URL, FakeHarnesses) {
        let root = try temporaryRoot(), fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "project"))
        store.arrange { $0.show(agent.id) }
        return (store, agent, root, fakes)
    }

    @Test func aSavedToolListLoadsAsChanges() throws {
        let (store, _, root, fakes) = try makeStore()
        store.show(.changes)
        store.shutdown()
        let file = root.appending(path: "workspaces.json")
        let saved = try String(contentsOf: file, encoding: .utf8)
        let old = saved.replacing(/"(lastPanel|panel)"\s*:\s*"changes"/) { "\"\($0.output.1)\":\"tools\"" }
        #expect(old.contains("\"tools\""))
        try old.write(to: file, atomically: true, encoding: .utf8)

        let loaded = AgentStore(root: root, makeHarness: fakes.make)
        defer { loaded.shutdown() }
        #expect(loaded.shownPanel == .changes)
        #expect(loaded.sessions.count == 1, "the rest of the file loads too")
    }

    @Test func thePanelOpensOnChangesUntilTheBrowserIsUsed() throws {
        let (store, _, root, fakes) = try makeStore()
        defer { store.shutdown() }
        store.toggleSidePanel()
        #expect(store.shownPanel == .changes)
        store.show(.browser)
        store.toggleSidePanel()
        #expect(store.shownPanel == nil)
        let relaunched = AgentStore(root: root, makeHarness: fakes.make)
        defer { relaunched.shutdown() }
        relaunched.toggleSidePanel()
        #expect(relaunched.shownPanel == .browser)
    }

    @Test func loadingAnOpenPanelKeepsTheSavedChains() throws {
        let (store, agent, root, fakes) = try makeStore()
        defer { store.shutdown() }
        let other = store.createAgent(harness: .claude, model: "haiku", folder: agent.folder)
        store.chain(agent.id, to: other.id)
        store.show(.changes)
        // Twice, because the first launch still has in memory what it dropped from the file.
        AgentStore(root: root, makeHarness: fakes.make).shutdown()
        let relaunched = AgentStore(root: root, makeHarness: fakes.make)
        defer { relaunched.shutdown() }
        #expect(relaunched.chains == store.chains)
        #expect(relaunched.shownPanel == .changes)
    }

    @Test func reopeningLeavesABrowserPaneWhereItIs() throws {
        let (store, agent, _, _) = try makeStore()
        defer { store.shutdown() }
        store.show(.browser)
        store.show(nil)
        store.arrange { $0.toggle(.browser(agent.id), beside: agent.id) }
        let panes = store.layout.panes.map(\.content)
        store.toggleSidePanel()
        #expect(store.shownPanel == .changes)
        #expect(store.layout.panes.map(\.content) == panes)
    }
}
