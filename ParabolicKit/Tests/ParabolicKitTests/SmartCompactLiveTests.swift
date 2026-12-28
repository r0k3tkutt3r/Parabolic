import Foundation
import Testing
@testable import ParabolicKit

/// Real conversations compacted at a stopping point. Off by default:
/// `PARABOLIC_LIVE=1 swift test --filter SmartCompactLiveTests`.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"))
struct SmartCompactLiveTests {
    private nonisolated static let agents = [(HarnessKind.claude, "haiku"), (.codex, "gpt-5.6-luna")]

    /// An agent whose conversation has just started to compact.
    private func compacting(_ harness: HarnessKind, _ model: String, next: String?) async throws -> (AgentStore, AgentSession) {
        let root = try temporaryRoot()
        // Not the app's own ledger: launching the app ends whatever that lists.
        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let server = CodexAppServer(ledger: ledger)
        let store = AgentStore(root: root) { kind in
            switch kind {
            case .claude: ClaudeHarness(ledger: ledger)
            case .codex: CodexHarness(server: server)
            }
        }
        store.compactAfter = { 1 }
        let agent = store.createAgent(harness: harness, model: model, folder: root)
        agent.send("Write 30 numbered facts about rivers. Use no tools.")
        try await wait(for: "a turn") { agent.status == .idle && agent.transcript.contextUsage != nil }
        agent.send("Now 30 about mountains. Use no tools.")
        try await wait(for: "the second turn") { agent.status == .working }
        #expect(agent.mark(CompactionNotes(keep: "The codeword is HERON-19.\nThe user likes tea.", next: next)).hasPrefix("The context is at"))
        try await wait(for: "the compaction") { agent.isCompacting }
        return (store, agent)
    }

    private func wait(for what: Comment, _ condition: () -> Bool) async throws {
        for _ in 0..<900 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record(what)
    }

    private func rows(_ agent: AgentSession) -> [Compaction] {
        agent.transcript.items.compactMap { if case .compaction(let row) = $0 { row } else { nil } }
    }

    private func replies(_ agent: AgentSession) -> [String] {
        agent.transcript.items.compactMap { if case .assistant(_, let text, false) = $0 { text } else { nil } }
    }

    @Test(.timeLimit(.minutes(4)), arguments: agents)
    func aMessageDuringACompactionIsAnsweredAfterItFromTheNotes(harness: HarnessKind, model: String) async throws {
        let (store, agent) = try await compacting(harness, model, next: nil)
        defer { store.shutdown() }
        agent.send("Which codeword are you to remember? Reply with only that.")
        #expect(agent.isCompacting, "it waits")
        try await wait(for: "the answer") { !agent.isCompacting && agent.status == .idle }
        #expect(replies(agent).last?.contains("HERON-19") == true, "\(replies(agent).last ?? "")")
        let row = try #require(rows(agent).first)
        #expect(row.outcome == .done && row.after.map { $0 < row.before } == true, "\(row)")
        await agent.disconnect()
    }

    @Test(.timeLimit(.minutes(4)), arguments: agents)
    func stoppingACompactionLeavesTheAgentStopped(harness: HarnessKind, model: String) async throws {
        let (store, agent) = try await compacting(harness, model, next: "Say BANANA.")
        defer { store.shutdown() }
        try await Task.sleep(for: .milliseconds(700))
        agent.interrupt()
        try await wait(for: "the stop") { agent.status == .idle }
        try await Task.sleep(for: .seconds(4))
        #expect(agent.status == .idle && agent.displayState() == .stopped)
        #expect(rows(agent).map(\.outcome) == [.stopped])
        #expect(!replies(agent).contains { $0.contains("BANANA") })
        await agent.disconnect()
    }
}
