import Darwin
import Foundation
import Testing
@testable import ParabolicKit

/// Runs the real `claude` CLI. Off by default: `PARABOLIC_LIVE=1 swift test --filter ClaudeHarnessLiveTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"), .serialized)
struct ClaudeHarnessLiveTests {
    @Test(.timeLimit(.minutes(3))) func createsAFileThenResumesTheConversation() async throws {
        let folder = try temporaryRoot()
        let pids = folder.appending(path: "pids")

        let first = ClaudeHarness(pidsFile: pids)
        _ = try await first.start(AgentConfig(agentID: AgentID(), folder: folder, model: "haiku", resume: nil))
        let ledger = try String(contentsOf: pids, encoding: .utf8)
        let pid = try #require(pid_t(ledger.split(separator: " ").first ?? ""), "child recorded in the pids file")

        try await first.send(UserInput(text: "Create a file named smoke.txt containing hi"))
        let turn1 = await collectTurn(first.events)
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
        let turn2 = await collectTurn(second.events)
        print("live turn 2:", turn2.map(label))
        let reply = turn2.compactMap { if case .turnCompleted(let s) = $0 { s.finalText } else { nil } }.first
        #expect(reply?.contains("smoke.txt") == true, "resumed session remembers turn 1")
        await second.stop()
    }

    /// Non-delta events up to and including the turn's closing idle status.
    private func collectTurn(_ events: AsyncStream<AgentEvent>) async -> [AgentEvent] {
        var seen: [AgentEvent] = []
        for await event in events where !isDelta(event) {
            seen.append(event)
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
