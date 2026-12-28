import Darwin
import Foundation
import Testing
@testable import ParabolicKit

/// Runs the real `codex app-server` through AgentStore. Off by default:
/// `PARABOLIC_LIVE=1 swift test --filter CodexHarnessLiveTests`.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"), .serialized)
struct CodexHarnessLiveTests {
    static let codeword = "TANGERINE-9"

    @Test(.timeLimit(.minutes(8))) func approvedCommandSharedServerAndResumeAfterRestart() async throws {
        let root = try temporaryRoot()
        let folder = root.appending(path: "work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let models = try await AgentStore.codexServer.models().map(\.id)
        print("live codex models:", models)
        let model = models.contains("gpt-5.6-luna") ? "gpt-5.6-luna" : try #require(models.first)

        let store = AgentStore(root: root)
        let agent = store.createAgent(harness: .codex, model: model, folder: folder)
        agent.send("Remember the codeword \(Self.codeword). Run the shell command `touch approved.txt` in the current "
                   + "folder with your own shell tool (not Rex, no skills), then reply in one short sentence.")
        try await finishTurn(agent)
        let cards = agent.transcript.items.compactMap { if case .approval(let c) = $0 { c } else { nil } }
        #expect(cards.contains { $0.state == .decided(.allowOnce) && $0.approval.summary.contains("approved.txt") },
                "the command waited for approval")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "approved.txt").path), "the approved command ran")
        let pid = try #require(await AgentStore.codexServer.pid)

        let other = store.createAgent(harness: .codex, model: model, folder: root.appending(path: "other"))
        other.send("Reply with exactly: second agent here")
        try await finishTurn(other)
        #expect(await AgentStore.codexServer.pid == pid, "both agents ran on one app-server process")
        #expect(other.record.sessionID != nil && other.record.sessionID != agent.record.sessionID)

        for session in store.sessions { await session.disconnect() }
        kill(-pid, SIGTERM)
        for _ in 0..<100 {
            if await AgentStore.codexServer.pid == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await AgentStore.codexServer.pid == nil, "the server is gone, as after a relaunch")

        let relaunched = AgentStore(root: root)
        let resumed = try #require(relaunched.session(agent.id))
        resumed.send("What was the codeword I gave you? Reply with the codeword only.")
        try await finishTurn(resumed)
        let reply = resumed.transcript.items.compactMap { if case .turnEnd(_, let s) = $0 { s.finalText } else { nil } }.last
        #expect(reply?.contains(Self.codeword) == true, "the resumed thread remembers the first turn")
        #expect(await AgentStore.codexServer.pid != pid, "a fresh server answered")

        for session in relaunched.sessions { await session.disconnect() }
        if let fresh = await AgentStore.codexServer.pid { kill(-fresh, SIGTERM) }
    }

    /// Waits for the turn under way to end, allowing only commands that touch approved.txt.
    private func finishTurn(_ agent: AgentSession) async throws {
        let deadline = ContinuousClock.now + .seconds(180)
        while ContinuousClock.now < deadline {
            for case .approval(let card) in agent.transcript.items where card.state == .pending {
                agent.respond(to: card.approval.id, card.approval.summary.contains("approved.txt") ? .allowOnce : .deny)
            }
            let items = agent.transcript.items
            let lastUser = items.lastIndex { if case .user = $0 { true } else { false } } ?? -1
            let ended = items.indices.contains { i in
                guard i > lastUser else { return false }
                switch items[i] {
                case .turnEnd, .failure: return true
                default: return false
                }
            }
            if ended && agent.status != .working && agent.status != .awaitingApproval {
                print("live \(agent.record.name):", items.map(describe))
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        Issue.record("turn timed out: \(agent.transcript.items.map(describe))")
    }

    private func describe(_ item: TranscriptItem) -> String {
        switch item {
        case .user(_, let text, _): "user \(text)"
        case .assistant(_, let text, _): "assistant \(text)"
        case .reasoning: "reasoning"
        case .tool(let card): "tool \(card.call.name) \(card.call.summary) error=\(card.result?.isError ?? false)"
        case .approval(let card): "approval \(card.approval.summary) \(card.state)"
        case .question(let card): "question \(card.question.items.map(\.prompt)) \(card.state)"
        case .plan(let card): "plan \(card.state)"
        case .turnEnd(_, let s): "turnEnd interrupted=\(s.interrupted) \(s.finalText)"
        case .failure(_, let message): "failure \(message)"
        case .handoff(_, let handoff): "handoff \(handoff.to.rawValue)"
        case .notice(_, let text): "notice \(text)"
        case .told(_, let text): "told \(text)"
        case .compaction(let compaction): "compaction \(compaction.title)"
        case .unknown(_, let type, _): "unknown \(type)"
        }
    }
}
