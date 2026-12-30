import Foundation
import Testing
@testable import ParabolicKit

/// A store with one user's agent, "lead", in the folder "project".
@MainActor private final class Desk {
    let root: URL
    let store: AgentStore
    let lead: AgentSession

    init() throws {
        root = try temporaryRoot()
        store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        store.modelOptions = { _ in [ModelOption(id: "small", displayName: "Small", isDefault: true)] }
        lead = store.createAgent(harness: .claude, model: "small", folder: root.appending(path: "project"), name: "lead")
    }

    func agent(_ name: String, in folder: String) -> AgentSession {
        store.createAgent(harness: .claude, model: "small", folder: root.appending(path: folder), name: name)
    }

    /// Has `caller` start an agent through the bridge, as one does with `spawn_agent`.
    func spawn(_ name: String, in folder: String, from caller: AgentSession) async throws -> AgentSession {
        let place = root.appending(path: folder)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        _ = try await store.perform(.spawnAgent(harness: .claude, model: nil, effort: "low", folder: place.path, prompt: "work"),
                                    for: caller.id)
        let agent = try #require(store.sessions.last)
        agent.rename(name, by: .user)
        return agent
    }

    func message(from sender: AgentSession, to target: AgentSession) async throws {
        _ = try await store.perform(.sendMessage(to: target.id.description, text: "hi"), for: sender.id)
    }

    func workspace(_ folder: String) throws -> Workspace { try #require(store.workspaces.first { $0.name == folder }) }

    func relaunched() -> AgentStore { AgentStore(root: root, makeHarness: FakeHarnesses().make) }
}

/// The sidebar as text: each folder, then its chats.
@MainActor private func listing(_ store: AgentStore, _ filter: AgentFilter = AgentFilter()) -> [String] {
    store.sidebarGroups(matching: filter).map { group in
        ([group.workspace.name + ":"] + group.agents.map(\.record.name)).joined(separator: " ")
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SidebarGroupsTests {
    @Test func aWorkerInAFolderOfItsOwnIsListedUnderItsOrchestrator() async throws {
        let desk = try Desk()
        let worker = try await desk.spawn("worker", in: "tree-1", from: desk.lead)
        let helper = try await desk.spawn("helper", in: "tree-2", from: worker)
        for store in [desk.store, desk.relaunched()] {
            #expect(listing(store) == ["project: lead worker helper"])
            #expect(store.listedFolders.map(\.lastPathComponent) == ["project"])
            #expect(store.sessions.map(store.otherFolder) == [nil, "tree-1", "tree-2"])
            #expect(store.session(helper.id)?.folder.lastPathComponent == "tree-2", "it still works where it was started")
        }
    }

    @Test func aWorkerInAFolderTheUserHasIsListedThere() async throws {
        let desk = try Desk()
        _ = desk.agent("mine", in: "other")
        let worker = try await desk.spawn("worker", in: "other", from: desk.lead)
        #expect(listing(desk.store) == ["project: lead", "other: mine worker"])
        #expect(desk.store.otherFolder(of: worker) == nil)
    }

    @Test func anAgentThatWasOnlyMessagedStaysInItsFolder() async throws {
        let desk = try Desk()
        let worker = try await desk.spawn("worker", in: "tree", from: desk.lead)
        worker.clear()
        try await desk.message(from: desk.lead, to: worker)
        #expect(worker.record.parent == desk.lead.id)
        #expect(listing(desk.store) == ["project: lead", "tree: worker"])
    }

    @Test func anAgentWhoseStarterIsGoneIsNobodysWorker() async throws {
        let desk = try Desk()
        let other = desk.agent("other", in: "project")
        desk.store.modelOptions = { [store = desk.store, lead = desk.lead.id] _ in
            store.removeAgent(lead)
            return [ModelOption(id: "small", displayName: "Small", isDefault: true)]
        }
        let agent = try await desk.spawn("agent", in: "tree", from: desk.lead)
        #expect(agent.record.isWorker == nil)
        try await desk.message(from: other, to: agent)
        #expect(agent.record.parent == other.id)
        #expect(listing(desk.store) == ["project: other", "tree: agent"])
    }

    @Test func aChatOfTheUsersMakesAWorkerFolderTheirsForGood() async throws {
        let desk = try Desk()
        _ = try await desk.spawn("worker", in: "tree", from: desk.lead)
        let mine = desk.agent("mine", in: "tree")
        #expect(listing(desk.store) == ["project: lead", "tree: worker mine"])
        desk.store.removeAgent(mine.id)
        #expect(listing(desk.store) == ["project: lead", "tree: worker"])
        #expect(listing(desk.relaunched()) == ["project: lead", "tree: worker"])
    }

    @Test func aForkAndAStartMakeAWorkerFolderTheUsersToo() async throws {
        let desk = try Desk()
        let first = try await desk.spawn("first", in: "tree-1", from: desk.lead)
        _ = try await desk.spawn("second", in: "tree-2", from: desk.lead)
        await eventually({ !first.status.isMidTurn }, "its turn ends")
        _ = try #require(desk.store.fork(first.id))
        #expect(listing(desk.store) == ["project: lead second", "tree-1: first first (fork)"])
        let target = StartDraft.Target.new(.claude, model: "small", folder: desk.root.appending(path: "tree-2"), mode: .default)
        desk.store.setStart(StartDraft(source: desk.lead.id, target: target, prompt: "go", includesFinalMessage: false))
        #expect(desk.store.listedFolders.map(\.lastPathComponent) == ["project", "tree-1", "tree-2"])
    }

    @Test func aWorkerWhoseOrchestratorIsRemovedShowsItsOwnFolder() async throws {
        let desk = try Desk()
        let worker = try await desk.spawn("worker", in: "tree-1", from: desk.lead)
        _ = try await desk.spawn("helper", in: "tree-2", from: worker)
        desk.store.removeAgent(desk.lead.id)
        for store in [desk.store, desk.relaunched()] { #expect(listing(store) == ["project:", "tree-1: worker helper"]) }
    }

    @Test func agentsInASavedCircleAreAllListed() async throws {
        let desk = try Desk()
        let first = try await desk.spawn("first", in: "tree-1", from: desk.lead)
        let second = try await desk.spawn("second", in: "tree-2", from: first)
        first.record.parent = second.id
        #expect(Set(desk.store.sidebarGroups().flatMap(\.agents).map(\.id)) == [desk.lead.id, first.id, second.id])
    }

    @Test func removingAFolderTakesTheWorkersListedInItAndTheirFolders() async throws {
        let desk = try Desk()
        _ = desk.agent("mine", in: "other")
        _ = try await desk.spawn("worker", in: "tree", from: desk.lead)
        _ = try await desk.spawn("guest", in: "other", from: desk.lead)
        desk.store.removeWorkspace(try desk.workspace("project"))
        for store in [desk.store, desk.relaunched()] {
            #expect(listing(store) == ["other: mine guest"])
            #expect(store.workspaces.map(\.name) == ["other"])
        }
    }

    @Test func removingAFolderKeepsTheWorkersInItThatAreListedElsewhere() async throws {
        let desk = try Desk()
        let cleared = try await desk.spawn("cleared", in: "tree", from: desk.lead)
        let worker = try await desk.spawn("worker", in: "tree", from: desk.lead)
        cleared.clear()
        #expect(listing(desk.store) == ["project: lead worker", "tree: cleared"])
        desk.store.removeWorkspace(try desk.workspace("tree"))
        for store in [desk.store, desk.relaunched()] {
            #expect(listing(store) == ["project: lead worker"])
            #expect(store.session(worker.id)?.folder.lastPathComponent == "tree")
        }
    }

    @Test func removingTheLastWorkerInAFolderDropsTheFolder() async throws {
        let desk = try Desk()
        let first = try await desk.spawn("first", in: "tree", from: desk.lead)
        let second = try await desk.spawn("second", in: "tree", from: desk.lead)
        desk.store.removeAgent(first.id)
        #expect(desk.store.workspaces.map(\.name) == ["project", "tree"])
        desk.store.removeAgent(second.id)
        #expect(desk.store.workspaces.map(\.name) == ["project"])
        desk.store.removeAgent(desk.lead.id)
        #expect(desk.store.workspaces.map(\.name) == ["project"], "the user's own folder stays, empty")
    }

    @Test func aFilterFindsAWorkerByEitherFolderAndDropsTheRest() async throws {
        let desk = try Desk()
        _ = desk.agent("mine", in: "other")
        _ = try await desk.spawn("worker", in: "tree", from: desk.lead)
        #expect(listing(desk.store, AgentFilter(text: "tree")) == ["project: worker"])
        #expect(listing(desk.store, AgentFilter(text: "project")) == ["project: lead worker"])
        #expect(listing(desk.store, AgentFilter(text: "project tree work")) == ["project: worker"])
        #expect(listing(desk.store, AgentFilter(text: "nothing")).isEmpty)
    }

    @Test func workerFoldersOfOneNameCanBeToldApart() async throws {
        let desk = try Desk()
        let first = try await desk.spawn("first", in: "a/tree", from: desk.lead)
        let second = try await desk.spawn("second", in: "b/tree", from: desk.lead)
        #expect([first, second].map(desk.store.otherFolder) == ["a/tree", "b/tree"])
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FolderOrderTests {
    /// Folders added as "project", "Tree 10", "empty", "tree 2"; the first and last were last active at the same time.
    private func makeDesk() throws -> Desk {
        let desk = try Desk()
        let ten = desk.agent("ten", in: "Tree 10")
        desk.store.addWorkspace(folder: desk.root.appending(path: "empty"))
        let two = desk.agent("two", in: "tree 2")
        desk.lead.record.lastActive = Date(timeIntervalSince1970: 1000)
        ten.record.createdAt = Date(timeIntervalSince1970: 2000)
        two.record.lastActive = Date(timeIntervalSince1970: 1000)
        return desk
    }

    private func names(_ store: AgentStore) -> [String] { store.sidebarGroups().map(\.workspace.name) }

    @Test(arguments: [(FolderOrder.oldestFirst, ["project", "Tree 10", "empty", "tree 2"]),
                      (.newestFirst, ["tree 2", "empty", "Tree 10", "project"]),
                      (.name, ["empty", "project", "tree 2", "Tree 10"]),
                      (.recentActivity, ["Tree 10", "project", "tree 2", "empty"])])
    func eachOrder(order: FolderOrder, expected: [String]) throws {
        let desk = try makeDesk()
        let added = desk.store.workspaces
        desk.store.folderOrder = order
        #expect(names(desk.store) == expected)
        #expect(desk.store.workspaces == added)
        #expect(desk.store.listedFolders == added.map(\.folder))
        #expect(desk.relaunched().folderOrder == order)
    }

    @Test func aWorkersTurnCountsForItsOrchestratorsFolder() async throws {
        let desk = try makeDesk()
        desk.store.folderOrder = .recentActivity
        let worker = try await desk.spawn("worker", in: "tree", from: desk.lead)
        worker.record.lastActive = Date(timeIntervalSince1970: 3000)
        #expect(names(desk.store) == ["project", "Tree 10", "tree 2", "empty"])
    }

    @Test func sortingByNameUsesTheNamesShown() throws {
        let desk = try Desk()
        _ = desk.agent("one", in: "z/app")
        _ = desk.agent("two", in: "b/app")
        desk.store.folderOrder = .name
        #expect(desk.store.sidebarGroups().map(\.workspace.folder) == ["b/app", "project", "z/app"].map {
            desk.root.appending(path: $0).standardizedFileURL
        })
    }

    @Test func aFileFromBeforeLoads() throws {
        let desk = try makeDesk()
        desk.store.folderOrder = .name
        let file = desk.root.appending(path: "workspaces.json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved.removeValue(forKey: "folderOrder") != nil)
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        let store = desk.relaunched()
        #expect(store.folderOrder == .oldestFirst)
        #expect(listing(store) == ["project: lead", "Tree 10: ten", "empty:", "tree 2: two"])
    }

    @Test(arguments: ["\"byColor\"", "7"])
    func anOrderThisVersionDoesNotKnowLoadsAsOldestFirst(order: String) throws {
        let desk = try makeDesk()
        desk.store.folderOrder = .name
        let file = desk.root.appending(path: "workspaces.json")
        let saved = try String(contentsOf: file, encoding: .utf8)
        let newer = saved.replacing("\"folderOrder\" : \"name\"", with: "\"folderOrder\" : \(order)")
        #expect(newer != saved)
        try newer.write(to: file, atomically: true, encoding: .utf8)
        let store = desk.relaunched()
        #expect(store.folderOrder == .oldestFirst)
        #expect(listing(store) == ["project: lead", "Tree 10: ten", "empty:", "tree 2: two"])
    }

    @Test func loadingAnOrderKeepsWhatElseWasSaved() throws {
        let desk = try makeDesk()
        desk.store.chain(desk.lead.id, to: desk.store.sessions[1].id)
        desk.store.folderOrder = .name
        _ = desk.relaunched()
        #expect(desk.relaunched().chains == desk.store.chains)
    }

    @Test func steppingThroughAgentsFollowsTheOrder() throws {
        let desk = try makeDesk()
        desk.store.folderOrder = .name
        desk.store.arrange { $0.show(desk.lead.id) }
        func walk(_ step: AgentStep) -> [String] {
            (0..<3).map { _ in
                desk.store.showAgent(step)
                return desk.store.panelAgent?.record.name ?? ""
            }
        }
        #expect(walk(.next) == ["two", "ten", "lead"])
        #expect(walk(.previous) == ["ten", "two", "lead"])
    }

    @Test func theNextRequestFollowsTheOrder() throws {
        let desk = try makeDesk()
        for agent in desk.store.sessions {
            agent.ingest(.status(.working))
            agent.ingest(.approvalRequested(Approval(id: ApprovalID(agent.record.name), tool: "Bash", summary: "ls")))
        }
        desk.store.folderOrder = .name
        let visited = (0..<3).map { _ in
            desk.store.showNextRequest()
            return desk.store.layout.focusedAgent.flatMap(desk.store.session)?.record.name
        }
        #expect(visited == ["lead", "two", "ten"])
    }
}
