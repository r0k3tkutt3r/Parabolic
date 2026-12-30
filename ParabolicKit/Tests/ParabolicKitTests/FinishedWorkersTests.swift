import Foundation
import Testing
@testable import ParabolicKit

/// A store with one user's agent, "lead", whose panes of finished workers close quickly. An agent asked for something
/// "long" works until its harness is told to end the turn; one asked to "fail" does.
@MainActor private final class Crew {
    let fakes = FakeHarnesses(FakeBehavior(turn: { text, _ in
        [.notice("started")] + (text.contains("long") ? [.status(.working)]
            : text.contains("fail") ? [.status(.working), .turnFailed("no luck"), .status(.idle)]
            : FakeBehavior.echo("done", "session-\(UUID().uuidString)"))
    }))
    let root: URL
    let store: AgentStore
    let lead: AgentSession
    private var harnesses: [AgentID: FakeHarness] = [:]

    init() throws {
        root = try temporaryRoot()
        store = AgentStore(root: root, makeHarness: fakes.make)
        store.modelOptions = { _ in [ModelOption(id: "small", displayName: "Small", isDefault: true)] }
        store.finishedPaneDelay = .milliseconds(40)
        lead = store.createAgent(harness: .claude, model: "small", folder: root.appending(path: "project"), name: "lead")
    }

    func spawn(_ name: String, _ prompt: String = "work", from caller: AgentSession? = nil) async throws -> AgentSession {
        let folder = root.appending(path: "tree-\(name)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await store.perform(.spawnAgent(harness: .claude, model: nil, effort: "low", folder: folder.path, prompt: prompt),
                                    for: (caller ?? lead).id)
        let agent = try #require(store.sessions.last)
        agent.rename(name, by: .user)
        harnesses[agent.id] = fakes.all.last
        return agent
    }

    func message(_ text: String, to target: AgentSession) async throws {
        _ = try await store.perform(.sendMessage(to: target.id.description, text: text), for: lead.id)
    }

    /// Only once the agent's last message has started its turn, which would otherwise come after these.
    func report(_ events: AgentEvent..., from agent: AgentSession) async throws {
        await eventually({
            let items = agent.transcript.items
            return items.count { if case .user = $0 { true } else { false } } == items.count { if case .notice = $0 { true } else { false } }
        }, "its turn starts")
        let harness = try #require(harnesses[agent.id])
        events.forEach(harness.report)
    }

    func finish(_ agent: AgentSession, interrupted: Bool = false) async throws {
        try await report(.turnCompleted(TurnSummary(finalText: "done", interrupted: interrupted)), .status(.idle), from: agent)
    }

    func hasPane(_ agent: AgentSession) -> Bool { store.layout.shows(.agent(agent.id)) }

    func close(_ agent: AgentSession) {
        store.arrange { layout in
            for pane in layout.panes where pane.content == .agent(agent.id) { layout.close(pane.id) }
        }
    }

    /// Starts workers that finish, and waits until they are hidden.
    func hidden(_ name: String, from caller: AgentSession? = nil) async throws -> AgentSession {
        let worker = try await spawn(name, from: caller)
        await eventually({ self.store.isHidden(worker) }, "\(name) is hidden")
        return worker
    }

    /// Waits until a worker that finishes only now has had its pane closed, by when every earlier one was looked at.
    func letOthersClose() async throws {
        let last = try await hidden("last")
        try await Task.sleep(for: .milliseconds(20))
        store.removeAgent(last.id)
    }

    func listed(_ filter: AgentFilter = AgentFilter()) -> [String] { names(store, filter) }
    func relaunched() -> AgentStore { AgentStore(root: root, makeHarness: fakes.make) }
}

@MainActor private func names(_ store: AgentStore, _ filter: AgentFilter = AgentFilter()) -> [String] {
    store.sidebarGroups(matching: filter).flatMap(\.agents).map(\.record.name)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FinishedWorkersTests {
    @Test func aFinishedWorkerLeavesUntilItGetsMoreWork() async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        #expect(crew.hasPane(worker) && crew.listed() == ["lead", "worker"])
        try await crew.report(.assistantMessage(id: "m", text: "all built"), from: worker)
        try await crew.finish(worker)
        await eventually({ !crew.hasPane(worker) }, "its pane closes")
        #expect(crew.listed() == ["lead"])
        #expect(names(crew.relaunched()) == ["lead"])
        #expect(try await crew.store.perform(.readTranscript(agent: "worker", last: 1), for: crew.lead.id) == "all built")

        try await crew.message("something long", to: worker)
        #expect(crew.listed() == ["lead", "worker"])
        #expect(!crew.hasPane(worker))
        try await crew.finish(worker)
        await eventually({ crew.listed() == ["lead"] }, "it leaves again")
    }

    enum Reason: CaseIterable, Sendable {
        case failed, stopped, needsApproval, planToReview, subagent, worker, chainFrom, chainTo, focused, draft, terminal, browser
    }

    @Test(arguments: Reason.allCases)
    func aWorkerStays(because reason: Reason) async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        let finishes = ![.failed, .stopped, .needsApproval].contains(reason)
        switch reason {
        case .failed: try await crew.report(.turnFailed("no luck"), .status(.idle), from: worker)
        case .stopped: try await crew.finish(worker, interrupted: true)
        case .needsApproval: try await crew.report(.approvalRequested(Approval(id: ApprovalID("a"), tool: "Bash", summary: "ls")), from: worker)
        case .planToReview: try await crew.report(.planProposed(ProposedPlan(id: "p", text: "Build it", reply: .message("Go"))), from: worker)
        case .subagent: try await crew.report(.subagent(Subagent(id: "call", title: "Look around")), from: worker)
        case .worker: _ = try await crew.spawn("helper", "long", from: worker)
        case .chainFrom: crew.store.chain(crew.lead.id, to: worker.id)
        case .chainTo: crew.store.chain(worker.id, to: crew.lead.id)
        case .focused: crew.store.arrange { $0.focus(.agent(worker.id)) }
        case .draft: crew.store.drafts.box(for: .agent(worker.id)).text = "and then"
        case .terminal: crew.store.arrange { $0.open(.terminal(worker.id), beside: worker.id) }
        case .browser: crew.store.arrange { $0.open(.browser(worker.id), beside: worker.id) }
        }
        if finishes { try await crew.finish(worker) }
        await eventually({ worker.status == (reason == .needsApproval ? .awaitingApproval : .idle) }, "it comes to rest")
        try await crew.letOthersClose()
        #expect(crew.hasPane(worker))
        #expect(crew.listed().contains("worker"))

        crew.close(worker)
        #expect(!crew.hasPane(worker))
        #expect(crew.listed().contains("worker") == (reason != .focused), "only its pane kept a focused one")
    }

    @Test func aPlanTheUserPassedOverKeepsNothing() async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        try await crew.report(.planProposed(ProposedPlan(id: "p", text: "Build it", reply: .message("Go"))), from: worker)
        try await crew.finish(worker)
        await eventually({ worker.status == .idle }, "it proposes the plan")
        try await crew.message("something else", to: worker)
        await eventually({ !crew.hasPane(worker) && crew.listed() == ["lead"] }, "it leaves")
    }

    @Test func aWorkerWaitsForItsOwnAndLeavesWithThem() async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        let helper = try await crew.spawn("helper", "long", from: worker)
        try await crew.finish(worker)
        try await crew.letOthersClose()
        #expect(crew.listed() == ["lead", "worker", "helper"])
        try await crew.finish(helper)
        await eventually({ !crew.hasPane(worker) && !crew.hasPane(helper) }, "both panes close")
        #expect(crew.listed() == ["lead"])
    }

    @Test func aWorkerThatCompactsLastLeavesAfterwards() async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        try await crew.report(.contextUsage(ContextUsage(usedTokens: 900_000, windowTokens: nil)), from: worker)
        await eventually({ worker.transcript.contextUsage != nil }, "it's long")
        _ = worker.mark(CompactionNotes(keep: "all of it"))
        try await crew.finish(worker)
        await eventually({ worker.isCompacting }, "it compacts")
        try await crew.letOthersClose()
        #expect(crew.hasPane(worker))
        try await crew.report(.compactionEnded(.done), .turnCompleted(TurnSummary(finalText: "")), .status(.idle), from: worker)
        await eventually({ !crew.hasPane(worker) && crew.listed() == ["lead"] }, "it leaves")
    }

    @Test func workThatComesDuringTheDelayKeepsThePane() async throws {
        let crew = try Crew()
        let worker = try await crew.spawn("worker", "long")
        crew.store.finishedPaneDelay = .milliseconds(150)
        try await crew.finish(worker)
        await eventually({ worker.status == .idle }, "its turn ends")
        #expect(crew.hasPane(worker) && crew.listed() == ["lead", "worker"])
        try await crew.message("something long", to: worker)
        try await Task.sleep(for: .milliseconds(300))
        #expect(crew.hasPane(worker))
    }

    /// As after a relaunch, before what waited goes out.
    @Test func aFinishedWorkerWithSomethingWaitingIsListed() async throws {
        let crew = try Crew()
        let worker = try await crew.hidden("worker")
        let idle = worker.record
        let waiting: [(inout AgentRecord) -> Void] = [
            { $0.inbox = [AgentMessage(text: "more", hops: 1)] },
            { $0.wait = LimitWait(until: .now, unsent: []) },
            { $0.compaction = .marked(CompactionNotes(keep: "all")) },
        ]
        for add in waiting {
            add(&worker.record)
            #expect(crew.listed() == ["lead", "worker"])
            worker.record = idle
            #expect(crew.listed() == ["lead"])
        }
    }

    @Test func withTheSettingOffNothingClosesOrHides() async throws {
        let crew = try Crew()
        _ = try await crew.hidden("early")
        crew.store.hidesFinishedWorkers = { false }
        #expect(crew.listed() == ["lead", "early"])
        let late = try await crew.spawn("late")
        await eventually({ late.status == .idle && late.record.sessionID != nil }, "it finishes")
        try await Task.sleep(for: .milliseconds(200))
        #expect(crew.hasPane(late))
        crew.close(late)
        #expect(crew.listed() == ["lead", "early", "late"])
        crew.store.hidesFinishedWorkers = { true }
        #expect(crew.listed() == ["lead"])
    }

    @Test func anAgentOfTheUsersStaysEvenIfAnotherWroteToIt() async throws {
        let crew = try Crew()
        let mine = crew.store.createAgent(harness: .claude, model: "small", folder: crew.lead.folder, name: "mine")
        crew.store.arrange { $0.open(.agent(mine.id), beside: crew.lead.id) }
        try await crew.message("work", to: mine)
        await eventually({ mine.status == .idle && mine.record.sessionID != nil }, "it finishes")
        try await crew.letOthersClose()
        #expect(mine.record.parent == crew.lead.id && crew.hasPane(mine))
        crew.close(mine)
        #expect(crew.listed() == ["lead", "mine"])
    }

    @Test func workersInASavedCircleLeaveToo() async throws {
        let crew = try Crew()
        let first = try await crew.spawn("first", "long"), second = try await crew.spawn("second", "long", from: first)
        first.record.parent = second.id
        try await crew.finish(first)
        try await crew.finish(second)
        await eventually({ !crew.hasPane(first) && !crew.hasPane(second) }, "both panes close")
        #expect(crew.listed() == ["lead"])
    }

    @Test func onlyTheFilterFindsAHiddenOne() async throws {
        let crew = try Crew()
        let worker = try await crew.hidden("worker")
        crew.store.arrange { $0.show(crew.lead.id) }
        #expect(crew.listed(AgentFilter(text: "work")) == ["worker"])
        #expect(crew.listed(AgentFilter(text: "lead")) == ["lead"])
        #expect(crew.store.agent(.next) == nil)
        crew.store.sidebarFilter.text = "work"
        #expect(crew.store.agent(.next) == worker.id)
    }

    @Test func theFilterFieldShowsWithAHiddenChatAndStaysWhileInUse() async throws {
        let crew = try Crew()
        func shows(isEditing: Bool = false) -> Bool { crew.store.showsFilterField(isEditing: isEditing) }
        #expect(!shows())
        let worker = try await crew.hidden("worker")
        #expect(shows())

        try await crew.message("something long", to: worker)
        #expect(!shows(), "nothing is hidden any more")
        #expect(shows(isEditing: true))
        for filter in [AgentFilter(text: " "), AgentFilter(needsInputOnly: true)] {
            crew.store.sidebarFilter = filter
            #expect(shows())
        }
        crew.store.sidebarFilter = AgentFilter()
        for _ in 0..<3 { _ = crew.store.createAgent(harness: .claude, model: "small", folder: crew.root) }
        #expect(!shows(), "five agents")
        _ = crew.store.createAgent(harness: .claude, model: "small", folder: crew.root)
        #expect(shows())
    }

    @Test func aHiddenWorkersTurnCountsForRecentActivity() async throws {
        let crew = try Crew()
        let worker = try await crew.hidden("worker")
        let other = crew.store.createAgent(harness: .claude, model: "small", folder: crew.root.appending(path: "other"), name: "other")
        crew.lead.record.lastActive = Date(timeIntervalSince1970: 1000)
        other.record.lastActive = Date(timeIntervalSince1970: 2000)
        worker.record.lastActive = Date(timeIntervalSince1970: 3000)
        crew.store.folderOrder = .recentActivity
        #expect(crew.listed() == ["lead", "other"])
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct FinishedWorkersRemovalTests {
    @Test func removingAnOrchestratorTakesItsHiddenWorkersAndLeavesTheListed() async throws {
        let crew = try Crew()
        let done = try await crew.spawn("done", "long")
        let deep = try await crew.spawn("deep", from: done)
        try await crew.finish(done)
        await eventually({ crew.store.isHidden(done) && crew.store.isHidden(deep) }, "both are hidden")
        let failed = try await crew.spawn("broken", "fail")
        let kept = try await crew.hidden("kept", from: failed)
        await eventually({ failed.status == .idle }, "it fails")
        func log(_ agent: AgentSession) -> Bool { FileManager.default.fileExists(atPath: agent.log.url.path) }
        #expect([done, deep, failed, kept].allSatisfy(log))

        #expect(crew.store.removalWarning(for: crew.lead.id)
                == "Its conversation history is deleted. The chats of its 2 finished workers are deleted too.")
        #expect(crew.store.removalWarning(for: failed.id)
                == "Its conversation history is deleted. The chat of its finished worker is deleted too.")
        crew.store.removeAgent(crew.lead.id)
        for store in [crew.store, crew.relaunched()] { #expect(store.sessions.map(\.id) == [failed.id, kept.id]) }
        await eventually({ !log(done) && !log(deep) }, "their logs are deleted")
        #expect(log(failed) && log(kept))
    }

    @Test func removingAFolderTakesItsAgentsHiddenWorkersInOthers() async throws {
        let crew = try Crew()
        let mine = crew.store.createAgent(harness: .claude, model: "small", folder: crew.root.appending(path: "tree-guest"), name: "mine")
        let guest = try await crew.hidden("guest")
        #expect(crew.store.homes[guest.id] == mine.record.workspaceID)
        crew.store.removeWorkspace(try #require(crew.store.workspaces.first { $0.id == crew.lead.record.workspaceID }))
        #expect(crew.store.sessions.map(\.id) == [mine.id])
    }

    @Test func deletingAFolderSaysHowManyWorkersGoFromOthers() async throws {
        let crew = try Crew()
        for name in ["one", "two", "busy"] {
            _ = crew.store.createAgent(harness: .claude, model: "small", folder: crew.root.appending(path: "tree-\(name)"), name: "my \(name)")
        }
        let project = try #require(crew.store.workspaces.first { $0.id == crew.lead.record.workspaceID })
        func warning(_ workers: String = "") -> String {
            "This will also delete all chats in this workspace. \(workers)The folder and its files will stay on disk."
        }
        // One in a folder added for it goes with the workspace's own chats, and a working one stays.
        _ = try await crew.hidden("own")
        _ = try await crew.spawn("busy", "long")
        #expect(crew.store.deletionWarning(for: project) == warning())
        let one = try await crew.hidden("one")
        #expect(crew.store.deletionWarning(for: project) == warning("The chat of its finished worker in another folder is deleted too. "))
        _ = try await crew.hidden("two", from: one)
        #expect(crew.store.deletionWarning(for: project) == warning("The chats of its 2 finished workers in other folders are deleted too. "))

        crew.store.removeWorkspace(project)
        #expect(crew.store.sessions.map(\.record.name) == ["my one", "my two", "my busy", "busy"])
    }
}
