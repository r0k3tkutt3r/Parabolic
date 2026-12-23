import Foundation
import Testing
@testable import ParabolicKit

/// Real agents name themselves through the real bridge. Off by default:
/// `PARABOLIC_LIVE=1 swift test --filter AgentNameLiveTests`.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"), .serialized)
struct AgentNameLiveTests {
    private final class Token {}

    @Test(.timeLimit(.minutes(4)), arguments: [(HarnessKind.claude, "haiku"), (.codex, "gpt-5.6-luna")])
    func anAgentNamesItselfDuringItsFirstTask(harness: HarnessKind, model: String) async throws {
        // A socket's path must fit in 104 bytes.
        let root = URL(filePath: "/tmp/pb-\(UUID().uuidString.prefix(8))")
        let folder = root.appending(path: "work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "func add(a: Int, b: Int) -> Int { a - b }\n".write(to: folder.appending(path: "Math.swift"), atomically: true, encoding: .utf8)
        // Not the app's own ledger: launching the app ends whatever that lists.
        let ledger = ProcessLedger(file: root.appending(path: "pids"))
        let server = CodexAppServer(ledger: ledger)
        let store = AgentStore(root: root) { kind in
            switch kind {
            case .claude: ClaudeHarness(ledger: ledger)
            case .codex: CodexHarness(server: server)
            }
        }
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        try store.openBridge(shim: Bundle(for: Token.self).bundleURL.deletingLastPathComponent().appending(path: "parabolic-mcp"))
        let agent = store.createAgent(harness: harness, model: model, folder: folder)
        let automatic = agent.record.name
        agent.send("Math.swift adds two numbers wrongly. Read it and tell me in one sentence what to change. Don't edit anything.")
        let deadline = ContinuousClock.now + .seconds(180)
        while agent.status.isMidTurn, ContinuousClock.now < deadline {
            for case .approval(let card) in agent.transcript.items where card.state == .pending {
                #expect(!card.approval.tool.contains("Rename"), "naming itself needs no approval")
                agent.respond(to: card.approval.id, .allowOnce)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        print("live name:", agent.record.name)
        for item in agent.transcript.items { print("live item:", String(describing: item).prefix(300)) }
        #expect(agent.record.name != automatic && agent.record.nameSource == .agent)
        #expect(agent.transcript.items.contains { if case .turnEnd = $0 { true } else { false } }, "the rename doesn't end the turn")
        #expect(!agent.transcript.items.contains { item in
            switch item { case .failure, .unknown: true; default: false }
        })
        await agent.disconnect()
    }
}
