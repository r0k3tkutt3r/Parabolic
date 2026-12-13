import Foundation
import Synchronization
import Testing
@testable import ParabolicKit

/// Plays one scripted turn per `send`, and records what the store asked of it.
final class FakeHarness: Harness {
    struct Calls: Sendable {
        var starts: [AgentConfig] = []
        var sends: [String] = []
        var interrupts = 0
        var stopped = false
    }

    let kind = HarnessKind.claude
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let sessionID: String
    let calls = Mutex(Calls())
    private let startError: (any Error)?

    init(sessionID: String, startError: (any Error)? = nil) {
        self.sessionID = sessionID
        self.startError = startError
        (events, continuation) = AsyncStream.makeStream()
    }

    func start(_ config: AgentConfig) async throws -> SessionRef? {
        calls.withLock { $0.starts.append(config) }
        if let startError { throw startError }
        return config.resume
    }

    func send(_ input: UserInput) async throws {
        calls.withLock { $0.sends.append(input.text) }
        if startError != nil { throw ClaudeHarness.Failure.notRunning }
        let message = "msg_\(UUID().uuidString):0"
        for e: AgentEvent in [
            .status(.working),
            .sessionStarted(SessionRef(id: sessionID), model: "claude-haiku"),
            .assistantDelta(id: message, text: "echo "),
            .assistantMessage(id: message, text: "echo \(input.text)"),
            .turnCompleted(TurnSummary(finalText: "echo \(input.text)")),
            .status(.idle),
        ] { continuation.yield(e) }
    }

    func interrupt() async throws { calls.withLock { $0.interrupts += 1 } }
    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {}
    func perform(_ action: HarnessAction) async throws {}
    func stop() async {
        calls.withLock { $0.stopped = true }
        continuation.finish()
    }
}

final class FakeHarnesses: Sendable {
    let made = Mutex<[FakeHarness]>([])
    let sessionID: String
    let startError: ClaudeHarness.Failure?
    init(sessionID: String = "sess-1", startError: ClaudeHarness.Failure? = nil) {
        self.sessionID = sessionID
        self.startError = startError
    }

    var make: @Sendable (HarnessKind) -> any Harness {
        { [self] _ in
            let h = FakeHarness(sessionID: sessionID, startError: startError)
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
        guard case .user(_, "hello")? = agent.transcript.items.first else {
            Issue.record("the user row appears before the harness answers")
            return
        }
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn finishes")
        agent.send("again")
        await eventually({ agent.transcript.items.count == 6 }, "second turn finishes")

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
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p"))
        agent.send("hi")
        await eventually({ agent.status == .idle && agent.record.sessionID != nil }, "turn finishes")
        store.removeAgent(agent.id)
        #expect(store.sessions.isEmpty)
        await eventually({ fakes.all.first?.calls.withLock { $0.stopped } == true }, "harness stopped")
        #expect(AgentStore(root: root, makeHarness: fakes.make).sessions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "sessions/\(agent.id).jsonl").path))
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

    @Test func codexSaysItIsNotHereYet() async throws {
        let root = try temporaryRoot()
        let store = AgentStore(root: root)
        let agent = store.createAgent(harness: .codex, model: "", folder: root.appending(path: "p"))
        #expect(agent.record.name == "Codex 1")
        agent.send("hi")
        await eventually({
            agent.transcript.items.contains { if case .failure(_, "Codex arrives in M2") = $0 { true } else { false } }
        }, "codex placeholder fails the turn")
        store.shutdown()
    }
}
