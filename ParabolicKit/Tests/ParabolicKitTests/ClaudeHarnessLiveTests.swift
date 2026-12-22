import Darwin
import Foundation
import Testing
@testable import ParabolicKit

/// Runs the real `claude` CLI. Off by default: `PARABOLIC_LIVE=1 swift test --filter ClaudeHarnessLiveTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"), .serialized)
struct ClaudeHarnessLiveTests {
    @Test(.timeLimit(.minutes(1))) func theLimitsLoadWithoutATurn() async throws {
        let windows = try await ClaudeLimits.load(ledger: ProcessLedger(file: temporaryRoot().appending(path: "pids")))
        #expect(windows.contains { $0.name == "five_hour" })
    }

    @Test(.timeLimit(.minutes(3))) func createsAFileThenResumesTheConversation() async throws {
        let folder = try temporaryRoot()
        let pids = folder.appending(path: "pids")

        let first = ClaudeHarness(pidsFile: pids)
        _ = try await first.start(AgentConfig(agentID: AgentID(), folder: folder, model: "haiku", resume: nil))
        let ledger = try String(contentsOf: pids, encoding: .utf8)
        let pid = try #require(pid_t(ledger.split(separator: " ").first ?? ""), "child recorded in the pids file")

        try await first.send(UserInput(text: "Create a file named smoke.txt containing hi"))
        let turn1 = await collectTurn(first)
        print("live turn 1:", turn1.map(label))
        for case .unknown(let type, let raw) in turn1 { print("live unknown \(type): \(raw.prefix(400))") }
        #expect(turn1.contains { if case .turnCompleted(let s) = $0 { !s.interrupted } else { false } })
        #expect(turn1.contains { if case .toolStarted = $0 { true } else { false } })
        let contents = try String(contentsOf: folder.appending(path: "smoke.txt"), encoding: .utf8)
        #expect(contents.trimmingCharacters(in: .whitespacesAndNewlines) == "hi")
        let session = try #require(turn1.lazy.compactMap { e -> SessionRef? in
            if case .sessionStarted(let ref, _) = e { ref } else { nil }
        }.first)

        await first.stop()
        #expect(kill(-pid, 0) == -1 && errno == ESRCH, "stop() killed the whole process group")
        #expect(try String(contentsOf: pids, encoding: .utf8).isEmpty, "exit removed the ledger entry")

        let second = ClaudeHarness(pidsFile: pids)
        _ = try await second.start(AgentConfig(agentID: AgentID(), folder: folder, model: "haiku", resume: session))
        try await second.send(UserInput(text: "What is the name of the file you just created? Reply with the file name only."))
        let turn2 = await collectTurn(second)
        print("live turn 2:", turn2.map(label))
        let reply = turn2.compactMap { if case .turnCompleted(let s) = $0 { s.finalText } else { nil } }.first
        #expect(reply?.contains("smoke.txt") == true, "resumed session remembers turn 1")
        await second.stop()
    }

    @MainActor @Test(.timeLimit(.minutes(3))) func aShellCommandWaitsForTheUsersAnswer() async throws {
        let root = try temporaryRoot()
        let folder = root.appending(path: "work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = AgentStore(root: root, makeHarness: { _ in ClaudeHarness(pidsFile: root.appending(path: "pids")) })
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        defer { store.shutdown() }

        agent.send("Run exactly this with the Bash tool: `touch allowed.txt`. Then reply with only the word: done.")
        try await until { agent.status == .awaitingApproval }
        let allowed = try #require(pendingApproval(agent))
        #expect(allowed.tool == "Bash")
        #expect(allowed.summary == "touch allowed.txt")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "allowed.txt").path), "nothing runs before the answer")
        agent.respond(to: allowed.id, .allowOnce)
        try await until { agent.status == .idle }
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "allowed.txt").path))
        #expect(lastReply(agent)?.lowercased().contains("done") == true)

        agent.send("Run exactly this with the Bash tool: `touch refused.txt`. If it is denied, do not retry; reply with only the word: denied.")
        try await until { agent.status == .awaitingApproval }
        let refused = try #require(pendingApproval(agent))
        agent.respond(to: refused.id, .deny)
        try await until { agent.status == .idle }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "refused.txt").path))
        #expect(agent.transcript.items.contains { if case .approval(let c) = $0 { c.approval.id == refused.id && c.state == .decided(.deny) } else { false } })
    }

    @MainActor private func until(_ condition: () -> Bool, timeout: Duration = .seconds(90)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor private func pendingApproval(_ agent: AgentSession) -> Approval? {
        agent.transcript.items.lazy.compactMap { if case .approval(let c) = $0, c.state == .pending { c.approval } else { nil } }.first
    }

    @MainActor private func lastReply(_ agent: AgentSession) -> String? {
        agent.transcript.items.lazy.reversed().compactMap { if case .assistant(_, let text, _) = $0 { text } else { nil } }.first
    }

    /// Non-delta events up to and including the turn's closing idle status. Allows every prompt.
    private func collectTurn(_ harness: ClaudeHarness) async -> [AgentEvent] {
        var seen: [AgentEvent] = []
        for await event in harness.events where !isIncidental(event) {
            seen.append(event)
            if case .approvalRequested(let approval) = event { try? await harness.respond(to: approval.id, .allowOnce) }
            if case .turnCompleted = event { continue }
            if case .status(.idle) = event, seen.contains(where: { if case .turnCompleted = $0 { true } else { false } }) { break }
            if case .status(.error) = event { break }
        }
        return seen
    }
}

/// Replays a raw capture and prints what the parser couldn't place:
/// `PARABOLIC_REPLAY=/path/run.jsonl swift test --filter replayCapture`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_REPLAY"] != nil))
func replayCapture() throws {
    let path = try #require(ProcessInfo.processInfo.environment["PARABOLIC_REPLAY"])
    var parser = ClaudeEventParser()
    for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
        for case .unknown(let type, let raw) in parser.parse(line: String(line)) {
            print("replay unknown \(type): \(raw.prefix(600))")
        }
    }
}
