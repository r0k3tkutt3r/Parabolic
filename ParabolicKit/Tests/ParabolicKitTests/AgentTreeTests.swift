import Foundation
import Testing
@testable import ParabolicKit

/// Which dots the tree has, what hangs from what, and in what order.
@MainActor @Suite struct AgentTreeTests {
    private let workspace = UUID()
    private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }

    private func agent(_ name: String, age: Int, under parent: AgentTree.Member? = nil, active: Int? = nil,
                       subagents: [Subagent] = [], earlier: Set<String> = []) -> AgentTree.Member {
        var record = AgentRecord(name: name, harness: .claude, model: "opus", workspaceID: workspace, createdAt: date(age))
        record.parent = parent?.record.id
        record.lastActive = active.map(date)
        return AgentTree.Member(record: record, subagents: subagents, earlier: earlier)
    }

    private func sub(_ id: String, in parent: String? = nil, _ status: Subagent.Status = .completed) -> Subagent {
        Subagent(id: id, parentID: parent, title: id, model: "haiku", status: status)
    }

    /// "Root(Worker(a,b),c)".
    private func outline(_ node: AgentTreeNode) -> String {
        node.children.isEmpty ? node.name : "\(node.name)(\(node.children.map(outline).joined(separator: ",")))"
    }

    private func outlines(_ members: [AgentTree.Member]) -> [String] { AgentTree.trees(of: members).map { outline($0.root) } }

    private func flattened(_ node: AgentTreeNode) -> [AgentTreeNode] { [node] + node.children.flatMap(flattened) }

    private func find(_ name: String, in members: [AgentTree.Member]) throws -> AgentTreeNode {
        try #require(AgentTree.trees(of: members).flatMap { flattened($0.root) }.first { $0.name == name })
    }

    // MARK: Shape

    @Test func fourLayersMixWorkersAndSubagents() throws {
        let root = agent("Lead", age: 1, subagents: [sub("scout")])
        let worker = agent("Worker", age: 2, under: root, subagents: [sub("reader"), sub("grep", in: "reader")])
        let second = agent("Second", age: 3, under: root)
        #expect(outlines([root, worker, second]) == ["Lead(Worker(reader(grep)),Second,scout)"])
    }

    @Test func sevenLayersKeepEveryDotsOwnParentAndOwner() throws {
        let a = agent("A", age: 1)
        let b = agent("B", age: 2, under: a)
        let c = agent("C", age: 3, under: b)
        let d = agent("D", age: 4, under: c, subagents: [sub("e"), sub("f", in: "e"), sub("g", in: "f")])
        let trees = AgentTree.trees(of: [d, b, a, c])
        #expect(trees.map { outline($0.root) } == ["A(B(C(D(e(f(g))))))"])
        let dots = flattened(try #require(trees.first).root)
        #expect(dots.map(\.id) == [a, b, c, d].map { .agent($0.record.id) }
                + ["e", "f", "g"].map { .subagent(owner: d.record.id, call: $0) })
    }

    @Test func childrenAreAgentsByAgeThenSubagentsAsTheyStartedThenTheFoldedDot() {
        let root = agent("Lead", age: 1, subagents: [sub("old", .stopped), sub("z", .running), sub("a", .running)], earlier: ["old"])
        let older = agent("Older", age: 2, under: root, active: 100)
        let newer = agent("Newer", age: 3, under: root, active: 900)
        #expect(outlines([newer, root, older]) == ["Lead(Older,Newer,z,a,+1)"])
    }

    @Test func aMissingParentMakesARoot() {
        let gone = agent("Gone", age: 0)
        let orphan = agent("Orphan", age: 1, under: gone)
        let child = agent("Child", age: 2, under: orphan)
        let alone = agent("Alone", age: 3, under: gone)
        #expect(outlines([orphan, child, alone]) == ["Orphan(Child)"])
    }

    @Test func aSubagentOfAnUnknownOneHangsFromTheAgent() {
        let root = agent("Lead", age: 1, subagents: [sub("lost", in: "never-reported"), sub("kept")])
        #expect(outlines([root]) == ["Lead(lost,kept)"])
    }

    @Test(.timeLimit(.minutes(1))) func aSavedCircleOfAgentsIsBrokenAtTheOldest() {
        var a = agent("A", age: 2), b = agent("B", age: 1), c = agent("C", age: 3)
        a.record.parent = c.record.id
        b.record.parent = a.record.id
        c.record.parent = b.record.id
        let hanger = agent("D", age: 4, under: a)
        // Walking from the hanger enters the circle from outside it.
        #expect(outlines([hanger, a, b, c]) == ["B(C(A(D)))"])
        // An older agent outside the circle doesn't break it: the cut is at the oldest one in it.
        let entered = agent("E", age: 0, under: c)
        #expect(outlines([entered, a, b, c, hanger]) == ["B(C(E,A(D)))"])
    }

    @Test(.timeLimit(.minutes(1))) func anAgentThatIsItsOwnParentIsARoot() {
        var self1 = agent("A", age: 1)
        self1.record.parent = self1.record.id
        #expect(outlines([self1, agent("B", age: 2, under: self1)]) == ["A(B)"])
    }

    @Test(.timeLimit(.minutes(1))) func aSavedCircleOfSubagentsHangsItsOldestFromTheAgent() {
        let root = agent("Lead", age: 1, subagents: [sub("x", in: "z"), sub("y", in: "x"), sub("z", in: "y"), sub("self", in: "self")])
        #expect(outlines([root]) == ["Lead(x(y(z)),self)"])
    }

    // MARK: Folding

    @Test func failedAndStoppedSubagentsOfEarlierTasksFoldIntoOneDotPerParent() throws {
        let subagents = [
            sub("broke", .failed), sub("halted", .stopped), sub("under", in: "broke", .failed), sub("lower", in: "under", .stopped),
            sub("now"), sub("n1", in: "now", .failed), sub("n2", in: "now", .stopped),
        ]
        let root = agent("Lead", age: 1, subagents: subagents, earlier: ["broke", "halted", "under", "lower", "n1", "n2"])
        #expect(outlines([root]) == ["Lead(now(+2),+4)"])
        let folded = try find("+4", in: [root])
        #expect(folded.id == .earlier(owner: root.record.id, parent: nil))
        #expect(folded.status == .idle)
        #expect(folded.statusText == "4 earlier subagents")
        #expect(folded.model == nil)
        #expect(try find("+2", in: [root]).id == .earlier(owner: root.record.id, parent: "now"))
    }

    /// It has to be there for the tree to see it out, but it keeps no failed one from folding.
    @Test func aFinishedSubagentOfAnEarlierTaskIsNotFolded() throws {
        let root = agent("Lead", age: 1, subagents: [sub("done"), sub("broke", .failed), sub("inner", in: "broke")],
                         earlier: ["done", "broke", "inner"])
        #expect(outlines([root]) == ["Lead(done,+1)"])
        #expect(try find("done", in: [root]).status == .finished)
    }

    @Test func oneFoldedSubagentIsSaidInTheSingular() throws {
        let root = agent("Lead", age: 1, subagents: [sub("broke", .failed)], earlier: ["broke"])
        #expect(outlines([root]) == ["Lead(+1)"])
        #expect(try find("+1", in: [root]).statusText == "1 earlier subagent")
    }

    @Test func anEarlierSubagentKeepsItsDotWhileItOrOneUnderItRunsOrIsCurrent() {
        let subagents = [
            sub("background", .running),
            sub("parent", .failed), sub("middle", in: "parent", .failed), sub("deep", in: "middle", .running),
            sub("sibling", in: "parent", .failed),
            sub("caller", .failed), sub("fresh", in: "caller", .failed),
            sub("done", .stopped), sub("done-child", in: "done", .stopped),
        ]
        let earlier = Set(subagents.map(\.id)).subtracting(["fresh"])
        #expect(outlines([agent("Lead", age: 1, subagents: subagents, earlier: earlier)])
                == ["Lead(background,parent(middle(deep),+1),caller(fresh),+2)"])
    }

    // MARK: Which trees, in what order

    @Test func onlyTreesOfTwoDotsOrMoreAreShown() {
        #expect(outlines([agent("A", age: 1), agent("B", age: 2)]) == [])
        #expect(outlines([agent("A", age: 1), agent("B", age: 2, subagents: [sub("s")])]) == ["B(s)"])
    }

    @Test func theMostRecentlyActiveTreeComesFirstWhicheverOfItsAgentsWasActive() {
        let a = agent("A", age: 1, active: 50), aWorker = agent("A1", age: 2, under: a, active: 500)
        let b = agent("B", age: 3, active: 400), bWorker = agent("B1", age: 4, under: b)
        // Never ran a turn, so when it was made counts.
        let c = agent("C", age: 450), cWorker = agent("C1", age: 6, under: c)
        #expect(outlines([b, bWorker, c, cWorker, a, aWorker]) == ["A(A1)", "C(C1)", "B(B1)"])
    }

    // MARK: Status

    @Test(arguments: [
        (AgentDisplayState.ready, AgentTreeNode.Status.idle, "Ready"),
        (.stopped, .idle, "Stopped"),
        (.working(.writing), .working, "Writing…"),
        (.waitingForReset(until: nil), .working, "Waiting for reset"),
        (.needs(.permission, count: 1), .awaiting, "Needs permission"),
        (.needs(.question, count: 2), .awaiting, "Needs an answer · 2 requests"),
        (.readyToContinue, .awaiting, "Continue?"),
        (.finished(isUnseen: true), .finished, "Finished"),
        (.finished(isUnseen: false), .finished, "Finished"),
        (.failed(cause: "boom"), .failed, "Error: boom"),
    ])
    func anAgentsDotSaysItsState(state: AgentDisplayState, status: AgentTreeNode.Status, words: String) throws {
        var root = agent("Lead", age: 1, subagents: [sub("s")])
        root.state = state
        let dot = try find("Lead", in: [root])
        #expect(dot.status == status)
        #expect(dot.statusText == words)
    }

    @Test(arguments: [
        (Subagent.Status.running, AgentTreeNode.Status.working, "Working…"),
        (.completed, .finished, "Finished"),
        (.failed, .failed, "Failed"),
        (.stopped, .idle, "Stopped"),
    ])
    func aSubagentsDotSaysItsState(of state: Subagent.Status, status: AgentTreeNode.Status, words: String) throws {
        let dot = try find("s", in: [agent("Lead", age: 1, subagents: [sub("s", state)])])
        #expect(dot.status == status)
        #expect(dot.statusText == words)
        #expect(dot.model == "haiku")
    }

    // MARK: The store

    @Test func theStoreBuildsTreesFromItsAgentsAndTheirTranscripts() throws {
        let store = AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses().make)
        let folders = ["one", "two"].map { URL(filePath: "/tmp/tree-test/\($0)/app", directoryHint: .isDirectory) }
        let lead = store.createAgent(harness: .claude, model: "opus", folder: folders[0], name: "Lead")
        let worker = store.createAgent(harness: .codex, model: "gpt-5.6-luna", folder: folders[1], name: "Worker")
        _ = store.createAgent(harness: .claude, model: "haiku", folder: folders[1], name: "Loner")
        worker.record.parent = lead.id

        lead.ingest(.userMessage(id: "first", text: "look"))
        lead.ingest(.status(.working))
        lead.ingest(.subagent(sub("old", .failed)))
        lead.ingest(.turnCompleted(TurnSummary(finalText: "done")))
        lead.ingest(.status(.idle))
        lead.ingest(.userMessage(id: "second", text: "again"))
        lead.ingest(.status(.working))
        lead.ingest(.subagent(sub("new", .running)))
        worker.ingest(.turnCompleted(TurnSummary(finalText: "done")))

        let tree = try #require(store.agentTrees.first)
        #expect(store.agentTrees.count == 1)
        #expect(outline(tree.root) == "Lead(Worker,new,+1)")
        #expect(tree.project == "one/app")
        #expect(tree.root.status == .working)
        #expect(tree.root.statusText == "Thinking…")
        let child = try #require(tree.root.children.first)
        #expect(child.status == .finished)
        #expect(child.harness == .codex)
        #expect(child.model == "gpt-5.6-luna")
    }
}

@MainActor @Suite struct SubagentRequestTests {
    @Test func requestsOutliveTheParentAndOnlyAlertOnce() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root)
        let child = Subagent(id: "child", title: "Read")
        let approval = Approval(id: ApprovalID("permission"), tool: "Bash", summary: "Read files", subagent: child.id)
        let question = Question(id: ApprovalID("question"), items: [], subagent: child.id)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }

        for event in [AgentEvent.status(.working), .subagent(child), .approvalRequested(approval), .questionAsked(question),
                      .turnCompleted(TurnSummary(finalText: "done")), .status(.idle)] {
            agent.ingest(event)
        }
        #expect(agent.status == .awaitingApproval)
        #expect(agent.displayState().needsInput)
        #expect(agent.transcript.pendingRequests.count == 2)
        #expect(store.agentTrees.first?.root.children.first?.status == .awaiting)
        #expect(store.agentTrees.first?.root.children.first?.statusText == "Needs permission · 2 requests")
        #expect(!store.hasWorkingAgent)
        #expect(alerts.filter { $0.kind == .approval }.count == 2)

        agent.respond(to: approval.id, .allowOnce)
        #expect(agent.status == .awaitingApproval)
        agent.answer(question: question.id, [:])
        #expect(agent.status == .idle)
        #expect(store.agentTrees.first?.root.children.first?.status == .working)
        #expect(store.hasWorkingAgent)
    }

    @Test func aResumedThreadKeepsItsDotAndRoutesItsPulseThere() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior())
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .codex, model: "sol", folder: root)
        let parent = Subagent(id: "parent", title: "Parent")
        let first = Subagent(id: "original", parentID: parent.id, title: "Read", model: "sol", status: .completed, thread: "thread")
        agent.send("resume")
        await eventually({ agent.status == .idle }, "the parent finishes")
        let harness = try #require(fakes.all.first)
        harness.report(.subagent(parent))
        harness.report(.subagent(first))
        harness.report(.subagent(Subagent(id: "resumed", title: "Resume", thread: "thread")))
        await eventually({ store.treePulses.count == 3 }, "all subagent transitions arrived")

        var running = first
        running.status = .running
        #expect(agent.transcript.subagents == [parent, running])
        #expect(store.agentTrees.first?.root.children.map(\.harness) == [.codex])
        let pulse = try #require(store.treePulses.last)
        #expect(pulse.to == .subagent(owner: agent.id, call: first.id))
        #expect(pulse.from == .subagent(owner: agent.id, call: parent.id))
        #expect(AgentTreeLayout(store.agentTrees).routes(for: [pulse]).first?.followsLine == true)
        await agent.disconnect()
    }
}

/// Which subagents belong to the task under way.
@Suite struct SubagentTaskTests {
    private func user(_ id: String) -> AgentEvent { .userMessage(id: id, text: id) }
    private func sub(_ id: String, in parent: String? = nil, _ status: Subagent.Status = .completed) -> AgentEvent {
        .subagent(Subagent(id: id, parentID: parent, title: id, status: status))
    }
    private func card(_ id: String, in parent: String? = nil) -> AgentEvent {
        .toolStarted(ToolCall(id: id, name: "Agent", inputJSON: "{}", summary: id, parentID: parent))
    }
    private let turnEnd: [AgentEvent] = [.turnCompleted(TurnSummary(finalText: "done")), .status(.idle)]

    @Test func aMessageBetweenTurnsStartsATask() {
        var transcript = Transcript(replaying: [user("1"), .status(.working), sub("a")] + turnEnd)
        #expect(transcript.earlierSubagents == [])
        transcript.apply(user("2"))
        transcript.apply(.status(.working))
        transcript.apply(sub("b"))
        #expect(transcript.earlierSubagents == ["a"])
    }

    @Test(arguments: [AgentStatus.working, .awaitingApproval, .waitingForReset])
    func aMessageThatSteersARunningTurnStartsNone(status: AgentStatus) {
        let transcript = Transcript(replaying: [user("1"), .status(.working), sub("a"), .status(status), user("2")])
        #expect(transcript.earlierSubagents == [])
    }

    @Test(arguments: [AgentStatus.idle, .finished, .error])
    func aMessageAfterATurnIsOverStartsOne(status: AgentStatus) {
        var transcript = Transcript(replaying: [user("1"), .status(.working), sub("a"), .status(status), user("2")])
        #expect(transcript.earlierSubagents == [])
        transcript.apply(.status(.working))
        #expect(transcript.earlierSubagents == ["a"])
    }

    @Test func theEndOfATurnLeavesASubagentRunning() {
        for end in [turnEnd, [.turnFailed("boom"), .status(.idle)]] {
            let transcript = Transcript(replaying: [user("1"), .status(.working), card("a"), sub("a", .running)] + end)
            #expect(transcript.subagents.map(\.status) == [.running])
            #expect(transcript.earlierSubagents == [])
        }
    }

    /// Its later news doesn't move an old subagent into the task that hears it.
    @Test func anEarlierSubagentThatFinishesLaterStaysEarlier() {
        let transcript = Transcript(replaying: [user("1"), .status(.working), sub("a", .running)] + turnEnd
                                    + [user("2"), .status(.working), sub("a")])
        #expect(transcript.earlierSubagents == ["a"])
        #expect(transcript.subagents.map(\.status) == [.completed])
    }

    @Test(arguments: [Subagent.Status.completed, .failed, .stopped])
    func aFinishedSubagentThatRunsAgainJoinsTheCurrentTask(ended: Subagent.Status) {
        var transcript = Transcript(replaying: [user("1"), .status(.working), sub("a", ended)] + turnEnd
                                    + [user("2"), .status(.working), sub("a", .running)])
        #expect(transcript.earlierSubagents == [])
        transcript.apply(sub("a"))
        #expect(transcript.earlierSubagents == [])
    }

    /// Such as its model becoming known.
    @Test func newsFromAnEarlierSubagentStillRunningDoesNotMoveIt() {
        let transcript = Transcript(replaying: [user("1"), .status(.working), sub("a", .running)] + turnEnd
                                    + [user("2"), .status(.working), sub("a", .running)])
        #expect(transcript.earlierSubagents == ["a"])
    }

    @Test func aSubagentKeptByARewindLeavesTheRemovedTask() {
        var transcript = Transcript(replaying: [user("1"), .status(.working), card("a"), sub("a")] + turnEnd
                                    + [user("2"), .status(.working), sub("a", .running), sub("a")] + turnEnd)
        transcript.apply(.rewound(toItem: "2"))
        #expect(transcript.subagents.map(\.id) == ["a"])
        #expect(transcript.earlierSubagents == [])
    }

    @Test func rewindingDropsTheSubagentsWhoseCardsItRemoves() {
        var transcript = Transcript(replaying: [user("1"), .status(.working), card("a"), sub("a"), card("a1", in: "a"), sub("a1", in: "a")] + turnEnd)
        for event in [user("2"), .status(.working), card("b"), sub("b"), card("b1", in: "b"), sub("b1", in: "b"),
                      // Reported under a removed one, with no card of its own.
                      sub("b2", in: "b1")] + turnEnd {
            transcript.apply(event)
        }
        transcript.apply(.rewound(toItem: "2"))
        #expect(transcript.subagents.map(\.id) == ["a", "a1"])
        // The task before the removed one is the current one again.
        #expect(transcript.earlierSubagents == [])
    }

    @Test func rewindingDropsALaterChildEvenInsideAnOlderCard() {
        // Started during the second task, by one from the first, so its card is in the first's.
        var transcript = Transcript(replaying: [user("1"), .status(.working), card("a"), sub("a", .running)] + turnEnd
                                    + [user("2"), .status(.working), card("a1", in: "a"), sub("a1", in: "a")] + turnEnd)
        transcript.apply(.rewound(toItem: "2"))
        #expect(transcript.subagents.map(\.id) == ["a"])
        #expect(transcript.earlierSubagents == [])
    }

    @Test func rewindingToASteeringMessageKeepsTheTask() {
        var transcript = Transcript(replaying: [user("0"), .status(.working), sub("old")] + turnEnd
                                    + [user("1"), .status(.working), card("a"), sub("a"), user("2"), card("b"), sub("b")] + turnEnd)
        transcript.apply(.rewound(toItem: "2"))
        #expect(transcript.subagents.map(\.id) == ["old", "a"])
        #expect(transcript.earlierSubagents == ["old"])
    }

    @Test func clearingDropsThemAll() {
        var transcript = Transcript(replaying: [user("1"), sub("a", .running), user("2")])
        transcript.apply(.cleared)
        #expect(transcript.subagents.isEmpty)
        #expect(transcript.earlierSubagents == [])
    }
}
