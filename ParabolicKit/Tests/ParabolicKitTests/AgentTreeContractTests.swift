import Foundation
import Testing
@testable import ParabolicKit

/// What the tree saves, and what opening it changes.
@MainActor @Suite struct AgentTreeContractTests {
    private let folder = URL(filePath: "/tmp", directoryHint: .isDirectory)

    @Test func aRecordSavedBeforeTheTreeStillLoadsAndALinkIsKept() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let first = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let second = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let file = root.appending(path: "workspaces.json")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("\"parent\""))
        let old = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(old.sessions.map(\.id) == [first.id, second.id])
        #expect(old.sessions.allSatisfy { $0.record.parent == nil })

        old.session(second.id)?.record.parent = first.id
        old.session(second.id)?.recordChanged()
        #expect(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(second.id)?.record.parent == first.id)
    }

    /// As version 0.1.2 wrote it.
    @Test func aWorkspaceFileFromBeforeTheTreeLoads() throws {
        let root = try temporaryRoot(), workspace = UUID(), agent = UUID()
        try Data("""
        {"agents": [{"createdAt": 788000000, "harness": "claude", "id": {"raw": "\(agent)"}, "model": "haiku", "name": "Claude 1",
          "nameSource": "automatic", "sessionID": "s", "workspaceID": "\(workspace)"}], "chains": [],
         "workspaces": [{"folder": "file:///tmp/", "id": "\(workspace)"}]}
        """.utf8).write(to: root.appending(path: "workspaces.json"))
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let record = try #require(store.sessions.first?.record)
        #expect(record.id == AgentID(agent) && record.sessionID == "s")
        #expect(record.parent == nil && record.lastActive == nil)
    }

    @Test func aSubagentIsSavedAndItsLatestStateWins() throws {
        let log = EventLog(url: try temporaryRoot().appending(path: "log.jsonl"))
        var subagent = Subagent(id: "call", title: "Look around")
        log.append(.subagent(subagent))
        subagent.model = "claude-haiku-5-5"
        subagent.status = .completed
        log.append(.subagent(subagent))
        #expect(Transcript(replaying: log.read()).subagents == [subagent])
    }

    @Test func aTurnThatEndsUnderTheTreeStaysUnseenUntilTheTreeCloses() async throws {
        let store = AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.arrange { $0.show(agent.id) }
        store.toggleTree()
        agent.ingest(.turnCompleted(TurnSummary(finalText: "done")))
        #expect(agent.hasUnseenResult)
        store.toggleTree()
        #expect(!agent.hasUnseenResult)
    }
}
