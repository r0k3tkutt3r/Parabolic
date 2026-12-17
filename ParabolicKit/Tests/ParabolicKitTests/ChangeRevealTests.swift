import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct ChangeRevealTests {
    private func calls(_ events: [AgentEvent]) -> [ToolCall] {
        events.compactMap { if case .toolStarted(let call) = $0 { call } else { nil } }
    }

    @Test func editCardsOfEitherHarnessNameTheirFiles() throws {
        let claude = calls(try Fixture.claudeEvents("create-file.jsonl"))
        #expect(claude.map(\.editedPaths) == [["/private/tmp/claude-501/s/061779757680/scratchpad/claude-scratch/hello.txt"]])
        let folder = CodexFixture.folder("filechange")
        let codex = calls(try CodexFixture.events("file-change.jsonl", folder: folder)).filter { $0.activity == .editing }
        #expect(codex.map(\.editedPaths) == [["\(folder)/notes.txt"]])
        #expect(ToolCall(id: "r", name: "Read", inputJSON: #"{"file_path":"/a"}"#, summary: "").editedPaths == [])
    }

    @Test func pathsAreMadeRelativeThroughSymlinks() throws {
        let name = "pb-\(UUID().uuidString.prefix(8))"
        let folder = URL(filePath: "/tmp/\(name)")
        try FileManager.default.createDirectory(at: folder.appending(path: "src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(AgentStore.relative("/private/tmp/\(name)/src/a.swift", to: folder) == "src/a.swift")
        #expect(AgentStore.relative("/tmp/\(name)/gone/deleted.txt", to: folder) == "gone/deleted.txt")
        #expect(AgentStore.relative("src/b.swift", to: folder) == "src/b.swift")
        #expect(AgentStore.relative("/elsewhere/c", to: folder) == "/elsewhere/c")
    }

    @Test func showingAChangeOpensTheFoldersDiffBesideTheAgent() throws {
        let root = try temporaryRoot()
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(FakeBehavior()).make)
        defer { store.shutdown() }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.arrange { $0.show(agent.id) }

        #expect(store.showChange(at: folder.appending(path: "a.txt").path, by: agent.id))
        #expect(store.layout.panes.map(\.content) == [.agent(agent.id), .diff(folder: agent.folder)])
        #expect(store.revealedChange?.path == "a.txt")
        let first = store.revealedChange
        store.showChange(at: "a.txt", by: agent.id)
        #expect(store.layout.panes.count == 2, "the open pane is reused")
        #expect(store.revealedChange != first, "asking again scrolls again")

        store.toggleChanges(of: agent.id)
        #expect(store.layout.panes.map(\.content) == [.agent(agent.id)])
        store.toggleChanges(of: agent.id)
        #expect(store.layout.shows(.diff(folder: agent.folder)))
    }
}
