import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

/// How a fake harness behaves, shared by every harness one `FakeHarnesses` makes.
struct FakeBehavior: Sendable {
    var sessionID = "sess-1"
    var startError: ClaudeHarness.Failure?
    /// The events one send plays.
    var turn: @Sendable (_ text: String, _ sessionID: String) -> [AgentEvent] = FakeBehavior.echo
    /// Yielded from stop() before the stream ends, like a process's last buffered lines.
    var lastWords: [AgentEvent] = []
    /// Exits before reporting a session when asked to resume, as a CLI does for a session it lost.
    var rejectsResume = false
    /// Whether a turn is still there to add text to.
    var readsAdditions = true
    /// The events one action plays.
    var performed: @Sendable (HarnessAction) -> [AgentEvent] = { _ in [] }

    static func echo(_ text: String, _ sessionID: String) -> [AgentEvent] {
        let message = "msg_\(UUID().uuidString):0"
        return [
            .status(.working),
            .sessionStarted(SessionRef(id: sessionID), model: "claude-haiku"),
            .assistantDelta(id: message, text: "echo "),
            .assistantMessage(id: message, text: "echo \(text)"),
            .turnCompleted(TurnSummary(finalText: "echo \(text)", checkpoint: "after \(text)")),
            .status(.idle),
        ]
    }
}

/// Plays one scripted turn per `send`, and records what the store asked of it.
final class FakeHarness: Harness {
    struct Calls: Sendable {
        var starts: [AgentConfig] = []
        var sends: [String] = []
        var attachments: [[ParabolicKit.Attachment]] = []
        var answers: [ApprovalID: QuestionAnswers?] = [:]
        var plans: [String: PlanDecision] = [:]
        var interrupts = 0
        var limitReads = 0
        var responses: [ApprovalID: ApprovalDecision] = [:]
        var stopped = false
        var additions: [String] = []
        var actions: [HarnessAction] = []
    }

    let kind = HarnessKind.claude
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let behavior: FakeBehavior
    let calls = Mutex(Calls())

    init(_ behavior: FakeBehavior) {
        self.behavior = behavior
        (events, continuation) = AsyncStream.makeStream()
    }

    func start(_ config: AgentConfig) async throws -> SessionRef? {
        calls.withLock { $0.starts.append(config) }
        if let startError = behavior.startError { throw startError }
        return config.resume
    }

    func send(_ input: UserInput) async throws {
        let resuming = calls.withLock { calls in
            calls.sends.append(input.text)
            calls.attachments.append(input.attachments)
            return calls.starts.last.map { $0.resume != nil || $0.branch != nil } ?? false
        }
        if behavior.startError != nil { throw ClaudeHarness.Failure.notRunning }
        if behavior.rejectsResume && resuming {
            continuation.yield(.turnFailed("No conversation found"))
            continuation.yield(.status(.error))
            continuation.finish()
            return
        }
        for e in behavior.turn(input.text, behavior.sessionID) { continuation.yield(e) }
    }

    func addToTurn(_ text: String) async throws -> Bool {
        calls.withLock { $0.additions.append(text) }
        return behavior.readsAdditions
    }
    func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool { origin.toolUseID == "own" }
    func interrupt() async throws { calls.withLock { $0.interrupts += 1 } }
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        calls.withLock { $0.responses[approval] = decision }
        continuation.yield(.status(.working))
    }
    func answer(_ question: ApprovalID, _ answers: QuestionAnswers?) async throws {
        calls.withLock { $0.answers[question] = answers }
        continuation.yield(.status(.working))
    }
    func respond(toPlan id: String, _ decision: PlanDecision) async throws {
        calls.withLock { $0.plans[id] = decision }
    }
    func perform(_ action: HarnessAction) async throws {
        calls.withLock { $0.actions.append(action) }
        for e in behavior.performed(action) { continuation.yield(e) }
    }
    func refreshLimits() async { calls.withLock { $0.limitReads += 1 } }
    func finishTurn() { continuation.yield(.status(.idle)) }
    /// Says something unprompted, as a harness does when its mode changes.
    func report(_ event: AgentEvent) { continuation.yield(event) }
    /// Ends as a CLI that died does: it says so, and only then does its stream close.
    func crash() {
        continuation.yield(.turnFailed("died"))
        continuation.yield(.status(.error))
        continuation.finish()
    }
    func stop() async {
        calls.withLock { $0.stopped = true }
        for e in behavior.lastWords { continuation.yield(e) }
        continuation.finish()
    }
}

final class FakeHarnesses: Sendable {
    let made = Mutex<[FakeHarness]>([])
    let behavior: FakeBehavior
    init(_ behavior: FakeBehavior = FakeBehavior()) { self.behavior = behavior }
    convenience init(sessionID: String = "sess-1", startError: ClaudeHarness.Failure? = nil) {
        self.init(FakeBehavior(sessionID: sessionID, startError: startError))
    }

    var make: @Sendable (HarnessKind) -> any Harness {
        { [self] _ in
            let h = FakeHarness(behavior)
            made.withLock { $0.append(h) }
            return h
        }
    }

    var all: [FakeHarness] { made.withLock { $0 } }
}

@MainActor
func eventually(_ condition: @MainActor () -> Bool, _ comment: Comment) async {
    for _ in 0..<400 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(comment)
}

func temporaryRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "parabolic-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor @Suite struct AgentStoreTests {
    @Test func agentsTranscriptsAndSessionIDsSurviveRelaunch() async throws {
        let root = try temporaryRoot()
        let folder = root.appending(path: "project")
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)

        let agent = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let second = store.createAgent(harness: .claude, model: "sonnet", folder: folder)
        #expect(agent.record.name == "Claude 1")
        #expect(second.record.name == "Claude 2")
        #expect(store.workspaces.count == 1, "both agents share the folder's workspace")
        #expect(fakes.all.isEmpty, "the harness starts lazily")

        agent.send("hello")
        guard case .user(_, "hello", _)? = agent.transcript.items.first else {
            Issue.record("the user row appears before the harness answers")
            return
        }
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn finishes")
        agent.send("again")
        await eventually({ agent.transcript.items.count == 6 && agent.status == .idle }, "second turn finishes")

        #expect(fakes.all.count == 1, "one harness serves every send")
        let calls = try #require(fakes.all.first).calls.withLock { $0 }
        #expect(calls.sends == ["hello", "again"])
        #expect(calls.starts.map(\.resume) == [nil])
        #expect(calls.starts.first?.folder == folder)
        #expect(calls.starts.first?.model == "haiku")

        let relaunched = FakeHarnesses(sessionID: "sess-1")
        let reopened = AgentStore(root: root, makeHarness: relaunched.make)
        #expect(reopened.workspaces == store.workspaces)
        #expect(reopened.sessions.map(\.record) == store.sessions.map(\.record))
        let restored = try #require(reopened.session(agent.id))
        #expect(restored.transcript.items == agent.transcript.items)
        #expect(restored.status == .idle)

        restored.send("still there?")
        await eventually({ restored.transcript.items.count == 9 }, "resumed turn finishes")
        #expect(relaunched.all.first?.calls.withLock { $0.starts.map(\.resume) } == [SessionRef(id: "sess-1")])
    }

    @Test func addingAFolderTwiceReturnsOneWorkspace() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let a = store.addWorkspace(folder: root.appending(path: "p"))
        let b = store.addWorkspace(folder: root.appending(path: "p/"))
        #expect(a == b)
        #expect(store.workspaces == [a])
    }

    @Test func removingAnAgentStopsItAndDeletesItsHistory() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(lastWords: [.assistantMessage(id: "late", text: "still talking")]))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        store.removeAgent(agent.id)
        #expect(store.sessions.isEmpty)
        await eventually({ fakes.all.first?.calls.withLock { $0.stopped } == true }, "harness stopped")
        #expect(AgentStore(root: root, makeHarness: fakes.make).sessions.isEmpty)
        let log = root.appending(path: "sessions/\(agent.id).jsonl").path
        await eventually({ !FileManager.default.fileExists(atPath: log) }, "history deleted")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!FileManager.default.fileExists(atPath: log), "an event in flight at removal doesn't write the log back")
    }

    @Test func removingAWorkspaceDeletesAllItsChatsAndKeepsTheFolder() async throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let folder = root.appending(path: "project")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let workspace = store.addWorkspace(folder: folder)
        let history = [AgentEvent.userMessage(id: "u1", text: "hello")]
        let first = store.createAgent(harness: .claude, model: "haiku", folder: folder, replaying: history)
        let second = store.createAgent(harness: .codex, model: "gpt", folder: folder, replaying: history)
        let kept = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "other"),
                                     replaying: history)
        store.arrange { $0.show(first.id) }
        store.chain(second.id, to: kept.id)

        store.removeWorkspace(workspace)

        let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(reopened.workspaces.map(\.id) == [kept.record.workspaceID])
        #expect(reopened.sessions.map(\.id) == [kept.id])
        #expect(reopened.layout == store.layout)
        #expect(store.layout.focusedAgent == nil)
        #expect(store.chains.isEmpty)
        await eventually({
            [first, second].allSatisfy { !FileManager.default.fileExists(atPath: $0.log.url.path) }
        }, "both deleted chats' histories are removed")
        #expect(FileManager.default.fileExists(atPath: kept.log.url.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aTurnCutShortByQuittingIsClosedForGood() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let call = ToolCall(id: "t1", name: "Bash", inputJSON: "{}", summary: "npm test")
        for e: AgentEvent in [.userMessage(id: "u1", text: "run the tests"), .status(.working), .toolStarted(call)] {
            agent.log.append(e)
        }

        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(reopened.status == .idle)
        guard case .tool(let card) = reopened.transcript.items[1] else { Issue.record("expected tool card"); return }
        #expect(!card.isRunning, "the tool card isn't left spinning")
        #expect(reopened.transcript.items.last == .failure(id: "failure-2", message: "Interrupted: Parabolic quit during this turn."))

        let again = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(again.transcript.items == reopened.transcript.items, "the settled turn was persisted, so it isn't settled twice")
        #expect(again.status == .idle)
    }

    @Test func aConversationThatCannotBeResumedStartsFreshOnTheNextSend() async throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn finishes")

        let relaunched = FakeHarnesses(FakeBehavior(sessionID: "sess-2", rejectsResume: true))
        let reopened = AgentStore(root: root, makeHarness: relaunched.make)
        let restored = try #require(reopened.session(agent.id))
        restored.send("still there?")
        await eventually({ restored.record.sessionID == nil }, "the lost session is forgotten")
        guard case .failure(_, let notice)? = restored.transcript.items.last else {
            Issue.record("the user is told why the history is gone")
            return
        }
        #expect(notice == "Couldn't resume the earlier Claude conversation. Your next message starts a new one without that history.")
        #expect(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id)?.record.sessionID == nil,
                "forgetting the session is saved")

        restored.send("hello again")
        await eventually({ restored.record.sessionID == "sess-2" && restored.status == .idle }, "a fresh session answers")
        #expect(relaunched.all.map { $0.calls.withLock { $0.starts.map(\.resume) } } == [[SessionRef(id: "sess-1")], [nil]])
    }

    @Test func partialTextOfAnInterruptedTurnSurvivesRelaunch() async throws {
        let root = try temporaryRoot()
        let interrupted = FakeBehavior(turn: { _, session in [
            .status(.working),
            .sessionStarted(SessionRef(id: session), model: "m"),
            .reasoningDelta(id: "m1:0", text: "Check the "),
            .reasoningDelta(id: "m1:0", text: "config first."),
            .assistantDelta(id: "m1:1", text: "Looking at "),
            .assistantDelta(id: "m1:1", text: "the config"),
            .turnCompleted(TurnSummary(finalText: "", interrupted: true)),
            .status(.idle),
        ] })
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(interrupted).make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("look")
        await eventually({ agent.record.sessionID != nil && agent.status == .idle }, "turn ends")
        #expect(agent.transcript.items.contains(.assistant(id: "m1:1", text: "Looking at the config", isStreaming: false)))
        #expect(agent.transcript.items.contains(.reasoning(id: "m1:0", text: "Check the config first.", isStreaming: false)))

        let restored = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(restored.transcript.items == agent.transcript.items)
    }

    @Test func theInterruptFixtureReplaysFromDiskAsItRanLive() async throws {
        let root = try temporaryRoot()
        let events = try Fixture.claudeEvents("interrupt.jsonl")
        let store = AgentStore(root: root, makeHarness: FakeHarnesses(FakeBehavior(turn: { _, _ in events })).make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("count slowly")
        await eventually({ agent.transcript.items.count >= 4 && agent.status == .idle }, "both turns end")
        let restored = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(restored.transcript.items == agent.transcript.items)
    }

    @Test func aFailedStartReportsOnceAndTheNextSendRetries() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(startError: .cliNotFound)
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ agent.status == .error }, "start failure surfaces")
        try await Task.sleep(for: .milliseconds(50))
        let failures = agent.transcript.items.filter { if case .failure = $0 { true } else { false } }
        #expect(failures == [.failure(id: "failure-1", message: ClaudeHarness.Failure.cliNotFound.description)])
        #expect(fakes.all.first?.calls.withLock { $0.sends } == [], "send never reached a harness that failed to start")
        agent.send("again")
        await eventually({ fakes.all.count == 2 }, "the next send starts a fresh harness")
    }

    @Test func answeringAnApprovalRoutesToTheHarnessAndSurvivesRelaunch() async throws {
        let root = try temporaryRoot()
        let approval = Approval(id: ApprovalID("req-1"), tool: "Bash", summary: "touch made.txt")
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .approvalRequested(approval)]
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("make a file")
        await eventually({ agent.status == .awaitingApproval }, "the request reaches the transcript")

        agent.respond(to: approval.id, .allowOnce)
        #expect(agent.transcript.items.last == .approval(ApprovalCard(approval: approval, state: .decided(.allowOnce))))
        await eventually({ fakes.all.first?.calls.withLock { $0.responses[approval.id] } == .allowOnce },
                         "the decision reaches the harness")
        await eventually({ agent.status == .working }, "work resumes")

        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        guard case .approval(let card)? = reopened.transcript.items.first(where: { $0.id == "approval-req-1" }) else {
            Issue.record("the approval card is persisted"); return
        }
        #expect(card.state == .decided(.allowOnce))
    }

    /// The record has to say what was sent, and with no grant that is a single allow.
    @Test(arguments: [(Grant?.none, ApprovalDecision.allowOnce), (Grant([.sameCommand]), .allowForSession)])
    func allowForSessionIsRecordedOnlyWhenThereIsAGrant(grant: Grant?, recorded: ApprovalDecision) async throws {
        let root = try temporaryRoot()
        let approval = Approval(id: ApprovalID("req-1"), tool: "Bash", summary: "touch made.txt", grant: grant)
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .approvalRequested(approval)]
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("make a file")
        await eventually({ agent.status == .awaitingApproval }, "the request reaches the transcript")

        agent.respond(to: approval.id, .allowForSession)
        #expect(agent.transcript.items.last == .approval(ApprovalCard(approval: approval, state: .decided(recorded))))
        await eventually({ fakes.all.first?.calls.withLock { $0.responses[approval.id] } == recorded },
                         "the harness hears what the record says")
    }

    @Test func quittingWhileAnApprovalWaitsExpiresIt() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let approval = Approval(id: ApprovalID("req-1"), tool: "Bash", summary: "rm -rf build")
        for e: AgentEvent in [.userMessage(id: "u1", text: "clean"), .status(.working), .approvalRequested(approval)] {
            agent.log.append(e)
        }
        let reopened = try #require(AgentStore(root: root, makeHarness: FakeHarnesses().make).session(agent.id))
        #expect(reopened.status == .idle)
        #expect(reopened.transcript.items[1] == .approval(ApprovalCard(approval: approval, state: .expired)))
    }

    @Test func aMessageSentMidTurnGoesStraightToTheHarness() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "long task" ? [.status(.working), .sessionStarted(SessionRef(id: session), model: "m")]
                                : []
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("long task")
        await eventually({ agent.record.sessionID != nil }, "turn under way")
        agent.send("also do X")
        await eventually({ fakes.all.first?.calls.withLock { $0.sends } == ["long task", "also do X"] },
                         "the steering message is sent without waiting for the turn")
        #expect(agent.status == .working)
    }

    @Test func switchingModelsKeepsTheAgentRunning() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hello")
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn finishes")

        agent.setModel("opus")
        agent.send("again")
        await eventually({ agent.transcript.items.count == 6 && agent.status == .idle }, "second turn finishes")
        let harness = try #require(fakes.all.first)
        #expect(fakes.all.count == 1, "the same process carries on")
        #expect(harness.calls.withLock { $0.actions } == [.setModel("opus")])
        #expect(harness.calls.withLock { $0.sends } == ["hello", "again"], "the switch reaches the harness before the next turn")
        #expect(AgentStore(root: root, makeHarness: fakes.make).session(agent.id)?.record.model == "opus",
                "the choice persists")
    }

    @Test func aModelChosenBeforeTheAgentStartsIsTheOneItStartsOn() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.setModel("opus")
        agent.send("hello")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        let calls = try #require(fakes.all.first).calls.withLock { $0 }
        #expect(calls.starts.map(\.model) == ["opus"])
        #expect(calls.actions.isEmpty)
    }

    @Test func anAgentCreatedFromEventsShowsAndPersistsThem() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let events: [AgentEvent] = [
            .userMessage(id: "u1", text: "hi"),
            .assistantMessage(id: "a1", text: "hello"),
            .turnCompleted(TurnSummary(finalText: "hello")),
        ]
        let agent = store.createAgent(harness: .codex, model: "m", folder: root.appending(path: "p"), replaying: events)
        #expect(agent.transcript.items.count == 3)
        let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(reopened.session(agent.id)?.transcript.items == agent.transcript.items)
    }
}

@MainActor @Suite struct OutsideEditTests {
    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func anEditMadeWhileRunningIsKeptAsideAndSaidSo() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let file = root.appending(path: "workspaces.json")
        #expect(store.outsideEdit == nil, "its own writes are no one's edit")

        try Data("first edit".utf8).write(to: file)
        agent.rename("Renamed")
        let first = try #require(store.outsideEdit)
        #expect(try text(first) == "first edit")
        #expect(try text(file).contains("Renamed"), "the agents are saved all the same")

        store.dismissOutsideEdit()
        agent.rename("Again")
        #expect(store.outsideEdit == nil)

        try Data("second edit".utf8).write(to: file)
        agent.rename("Once more")
        let second = try #require(store.outsideEdit)
        #expect(second != first)
        #expect(try text(first) == "first edit" && text(second) == "second edit")
    }

    @Test func anEditThatCannotBeKeptIsNotWrittenOver() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let file = root.appending(path: "workspaces.json")
        try Data("edit".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        agent.rename("Renamed")
        #expect(try text(file) == "edit")
    }
}

@MainActor @Suite struct PaneFocusTests {
    @Test func aTurnEndingOutsideTheFocusedPaneStaysMarkedUntilFocused() async throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let watched = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let background = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        store.arrange { $0.show(watched.id) }
        store.arrange { $0.split(.row, content: .agent(background.id)) }
        store.arrange { $0.focus(index: 0) }

        watched.send("hi")
        background.send("hi")
        await eventually({ watched.status == .idle && background.status == .idle && background.transcript.items.count == 3 },
                         "both turns finish")
        #expect(!watched.hasUnseenResult, "the focused pane's result was seen as it arrived")
        #expect(background.hasUnseenResult)

        store.arrange { $0.focus(index: 1) }
        #expect(!background.hasUnseenResult, "focusing the pane marks it seen")
    }

    @Test func theUnseenMarkSurvivesARelaunchUntilThePaneIsFocused() async throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let watched = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let background = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        store.arrange { $0.show(watched.id) }
        background.send("hi")
        await eventually({ background.status == .idle && background.transcript.items.count == 3 }, "the turn finishes")

        let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(reopened.session(background.id)?.hasUnseenResult == true)
        #expect(reopened.session(watched.id)?.hasUnseenResult == false)

        reopened.arrange { $0.show(background.id) }
        let again = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(again.session(background.id)?.hasUnseenResult == false, "seen stays seen")
    }

    @Test func aTurnCutShortByQuittingIsMarkedOnEveryLaunchUntilSeenExceptInTheFocusedPane() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let cutShort: [AgentEvent] = [.userMessage(id: "u", text: "go"), .status(.working)]
        let watched = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), replaying: cutShort)
        let background = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"), replaying: cutShort)
        store.arrange { $0.show(watched.id) }

        for _ in 1...2 {
            let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
            #expect(reopened.session(background.id)?.hasUnseenResult == true)
            #expect(reopened.session(watched.id)?.hasUnseenResult == false)
        }
    }

    @Test func theLayoutSurvivesRelaunchWithoutRemovedAgents() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        let kept = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        let removed = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        store.arrange { $0.show(kept.id) }
        store.arrange { $0.split(.column, content: .agent(removed.id)) }
        store.removeAgent(removed.id)

        let reopened = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        #expect(reopened.layout == store.layout)
        #expect(reopened.layout.panes.map(\.content) == [.agent(kept.id), .newChat(folder: nil)])
    }

    @Test func aCompletedTurnAlertsOnceWithTheAgentsNameAndFirstLine() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"),
             .turnCompleted(TurnSummary(finalText: "## Fixed the race\n\nIt was the queue.")), .status(.idle)]
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("go")
        await eventually({ !alerts.isEmpty }, "the finished turn alerts")
        try await Task.sleep(for: .milliseconds(50))
        #expect(alerts == [AgentAlert(event: .turnCompleted(TurnSummary(finalText: "Fixed the race")),
                                      agentID: agent.id, agentName: agent.record.name, folder: "p")])
        #expect(alerts.first?.title == agent.record.name)
        #expect(alerts.first?.folder == "p")
        #expect(alerts.first?.body == "Finished: Fixed the race")
    }

    @Test func aFailedTurnAlerts() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(startError: .cliNotFound)
        let store = AgentStore(root: root, makeHarness: fakes.make)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ !alerts.isEmpty }, "the failure alerts")
        #expect(alerts.map(\.kind) == [.failed])
        #expect(alerts.first?.body == "Can't find the claude CLI")
    }

    @Test func aStopReportedTwiceAlertsOnce() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"),
             .turnFailed("Claude exited"), .turnFailed("Couldn't resume"), .status(.idle)]
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("go")
        await eventually({ agent.status == .idle }, "the turn ends")
        #expect(alerts.map(\.body) == ["Error: Claude exited"])
    }

    @Test func anApprovalRequestAlerts() async throws {
        let root = try temporaryRoot()
        let approval = Approval(id: ApprovalID("req-1"), tool: "Bash", summary: "touch made.txt")
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, session in
            [.status(.working), .sessionStarted(SessionRef(id: session), model: "m"), .approvalRequested(approval)]
        }))
        let store = AgentStore(root: root, makeHarness: fakes.make)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("make a file")
        await eventually({ !alerts.isEmpty }, "the approval alerts")
        #expect(alerts.map(\.kind) == [.approval])
        #expect(alerts.first?.body == "Review permission: touch made.txt")
    }

    @Test func aTurnCutShortByQuittingDoesNotAlertOnRelaunch() throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        var alerts: [AgentAlert] = []
        store.onAlert = { alerts.append($0) }
        let cutShort: [AgentEvent] = [.userMessage(id: "u1", text: "run the tests"), .status(.working)]
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"),
                                      replaying: cutShort)
        guard case .failure(_, let message)? = agent.transcript.items.last else {
            Issue.record("the cut-short turn is closed"); return
        }
        #expect(message == "Interrupted: Parabolic quit during this turn.")
        #expect(alerts.isEmpty)
    }
}
