import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct ConversationTests {
    /// Gives each new session its own id, as a real harness does.
    private nonisolated static let turns: @Sendable (String, String) -> [AgentEvent] = { text, _ in FakeBehavior.echo(text, "session-\(text)") }

    private func makeStore(_ fakes: FakeHarnesses, root: URL? = nil, outside: [EarlierConversation] = [],
                           history: [AgentEvent] = []) throws -> AgentStore {
        let store = AgentStore(root: try root ?? temporaryRoot(), makeHarness: fakes.make)
        store.cliSessions = CLISessions(list: { _, _ in outside }, read: { _, _, _ in history })
        return store
    }

    private func texts(_ session: AgentSession) -> [String] {
        session.transcript.items.compactMap { if case .user(_, let text, _) = $0 { text } else { nil } }
    }

    private func say(_ text: String, to agent: AgentSession) async {
        agent.send(text)
        await eventually({ agent.record.sessionID != nil && agent.status == .idle }, "\(text) is answered")
    }

    private func reopen(_ title: String, in agent: AgentSession, _ store: AgentStore) async throws {
        let found = await store.earlierConversations(of: agent)
        try await store.reopen(try #require((found.own + found.fromCLI).first { $0.title == title }), in: agent)
    }

    @Test func aClearedConversationReopensAndTheCurrentOneJoinsTheList() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: Self.turns))
        let store = try makeStore(fakes)
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        for text in ["one", "two", "three"] {
            if text != "one" { agent.clear() }
            await say(text, to: agent)
        }
        #expect(await store.earlierConversations(of: agent).own.map(\.title) == ["two", "one"])

        try await reopen("one", in: agent, store)
        #expect(texts(agent) == ["one"] && agent.status == .idle)
        #expect(await store.earlierConversations(of: agent).own.map(\.title) == ["three", "two"])
        let relaunched = try #require(AgentStore(root: store.root, makeHarness: fakes.make).session(agent.id))
        #expect(relaunched.transcript.items == agent.transcript.items && relaunched.record.sessionID == "session-one")

        agent.send("more")
        await eventually({ texts(agent) == ["one", "more"] && agent.status == .idle }, "it goes on")
        #expect(fakes.all.last?.calls.withLock { $0.starts.first?.resume?.id } == "session-one")
        try await reopen("three", in: agent, store)
        #expect(texts(agent) == ["three"], "nothing is lost on the way back and forth")
    }

    @Test func aConversationClearedMidTurnReopensSettled() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, _ in
            [.status(.working), .sessionStarted(SessionRef(id: "s"), model: "m"), .assistantDelta(id: "a", text: "half")]
        }))
        let store = try makeStore(fakes)
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        agent.send("long")
        await eventually({ agent.transcript.items.count == 2 }, "it's answering")
        await #expect(store.earlierConversations(of: agent).own.isEmpty)
        agent.clear()
        try await reopen("long", in: agent, store)
        #expect(agent.status == .idle)
        #expect(agent.transcript.items.contains { if case .assistant(_, "half", false) = $0 { true } else { false } })
    }

    @Test func nothingReopensMidTurn() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, _ in
            text == "long" ? [.status(.working)] : Self.turns(text, "")
        }))
        let store = try makeStore(fakes)
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        await say("one", to: agent)
        agent.clear()
        agent.send("long")
        try await reopen("one", in: agent, store)
        #expect(texts(agent) == ["long"])
        _ = agent.submit("/resume", commands: .bundled, set: .claude)
        #expect(agent.conversationSearch == nil)
        #expect(agent.transcript.items.contains { if case .notice(_, let text) = $0 { text.contains("/resume has to wait") } else { false } })
    }

    @Test func aRewoundConversationReopensWhereItWasCut() async throws {
        let store = try makeStore(FakeHarnesses())
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        await say("one", to: agent)
        await say("two", to: agent)
        let second = try #require(agent.transcript.items.last { if case .user = $0 { true } else { false } }?.id)
        #expect(agent.rewind(to: second) == "two")
        agent.clear()
        #expect(agent.record.branch == nil, "a cleared agent doesn't branch from what it forgot")
        try await reopen("one", in: agent, store)
        #expect(texts(agent) == ["one"])
        #expect(agent.record.branch == SessionBranch(from: SessionRef(id: "sess-1"), upTo: "after one"))
    }

    @Test func aConversationFromBeforeAHandoffGoesBackToItsHarness() async throws {
        let store = try makeStore(FakeHarnesses())
        let agent = store.createAgent(harness: .codex, model: "gpt", folder: store.root)
        let handoff = Handoff(from: .claude, fromModel: "opus", to: .codex, toModel: "gpt", message: "go on")
        // As logged before conversations said what they were on.
        agent.log.append(contentsOf: [
            .sessionStarted(SessionRef(id: "a"), model: ""), .userMessage(id: "1", text: "first"), .cleared,
            .sessionStarted(SessionRef(id: "b"), model: ""), .userMessage(id: "2", text: "second"),
            .handedOff(handoff), .sessionStarted(SessionRef(id: "c"), model: ""), .cleared,
        ])
        try await reopen("first", in: agent, store)
        #expect((agent.record.harness, agent.record.model, agent.record.sessionID) == (.claude, "opus", "a"))
        try await reopen("second", in: agent, store)
        #expect((agent.record.harness, agent.record.model, agent.record.sessionID) == (.codex, "gpt", "c"))
        try await reopen("first", in: agent, store)
        #expect((agent.record.harness, agent.record.model, agent.record.sessionID) == (.claude, "opus", "a"))
    }

    @Test func aCLISessionOpensWithItsMessagesAndSaysWhatIsMissing() async throws {
        let session = EarlierConversation(id: "outside", title: "Fix it", date: .now)
        let fakes = FakeHarnesses(FakeBehavior(sessionID: "outside"))
        let store = try makeStore(fakes, outside: [session], history: [
            .userMessage(id: "1", text: "Fix it"), .assistantMessage(id: "2", text: "Fixed."),
            .turnCompleted(TurnSummary(finalText: "Fixed.", checkpoint: "2")),
        ])
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        await say("mine", to: agent)
        agent.clear()
        await say("mine", to: agent)
        #expect(await store.earlierConversations(of: agent).fromCLI.isEmpty, "it's this agent's current one")
        let other = store.createAgent(harness: .claude, model: "m", folder: store.root)
        #expect(await store.earlierConversations(of: other).fromCLI.isEmpty, "and not another's to take")
        agent.clear()
        #expect(await store.earlierConversations(of: other).fromCLI == [session])

        try await store.reopen(session, in: other)
        #expect(texts(other) == ["Fix it"])
        #expect(other.transcript.items.contains { if case .notice(_, let text) = $0 { text.contains("outside Parabolic") } else { false } })
        #expect(other.record.sessionID == "outside")
        other.clear()
        let found = await store.earlierConversations(of: other)
        #expect(found.own.map(\.id) == ["outside"] && found.fromCLI.isEmpty, "listed once")
    }

    @Test func aSessionAnotherAgentIsOnOpensAsACopy() async throws {
        let store = try makeStore(FakeHarnesses())
        let agent = store.createAgent(harness: .claude, model: "m", folder: store.root)
        await say("one", to: agent)
        let forked = try #require(store.fork(agent.id))
        forked.clear()
        try await reopen("one", in: forked, store)
        #expect(forked.record.sessionID == nil)
        #expect(forked.record.branch == SessionBranch(from: SessionRef(id: "sess-1")))
    }

    // MARK: Claude's files

    /// Written by hand in the shape of Claude Code 2.1.354's session files.
    private func claudeSessions(_ sessions: [String: [String]], folder: URL) throws -> ClaudeSessions {
        let root = try temporaryRoot()
        let directory = root.appending(path: folder.realPath.replacing(/[^A-Za-z0-9]/, with: "-"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (id, lines) in sessions {
            try Data(lines.joined(separator: "\n").utf8).write(to: directory.appending(path: "\(id).jsonl"))
        }
        return ClaudeSessions(root: root)
    }

    private func line(_ id: String, after parent: String?, _ role: String, _ content: String, cwd: URL,
                      entrypoint: String = "cli", _ extra: String = "") -> String {
        "{\"type\":\"\(role)\",\"uuid\":\"\(id)\",\"parentUuid\":\(parent.map { "\"\($0)\"" } ?? "null"),\"isSidechain\":false,"
            + "\"cwd\":\"\(cwd.realPath)\",\"entrypoint\":\"\(entrypoint)\",\(extra)\"message\":{\"role\":\"\(role)\",\"content\":\(content)}}"
    }

    @Test func claudesSessionsAreTheOnesPeopleHadInTheFolder() async throws {
        let folder = try temporaryRoot(), elsewhere = try temporaryRoot()
        let sessions = try claudeSessions([
            "typed": [line("1", after: nil, "user", "\"<command-name>/clear</command-name>\"", cwd: folder),
                      line("2", after: "1", "user", "\"\\nFix the parser\\nplease\"", cwd: folder)],
            "named": [line("1", after: nil, "user", "\"hi\"", cwd: folder), #"{"type":"ai-title","aiTitle":"Greeting"}"#],
            "program": [line("1", after: nil, "user", "\"hi\"", cwd: folder, entrypoint: "sdk-cli")],
            "elsewhere": [line("1", after: nil, "user", "\"hi\"", cwd: elsewhere)],
            "empty": [#"{"type":"mode"}"#],
        ], folder: folder)
        let found = await sessions.list(in: folder)
        #expect(Set(found.map(\.title)) == ["Fix the parser", "Greeting"])
        #expect(found.allSatisfy { $0.date != nil })
    }

    @Test func aClaudeSessionReadsAsItsMessagesWithoutRewoundOnes() async throws {
        let folder = try temporaryRoot()
        let sessions = try claudeSessions(["s": [
            line("u1", after: nil, "user", #"[{"type":"text","text":"Fix it"},{"type":"image","source":{}}]"#, cwd: folder),
            line("a1", after: "u1", "assistant", #"[{"type":"thinking","thinking":"hm"}]"#, cwd: folder),
            line("a2", after: "a1", "assistant", #"[{"type":"tool_use","id":"t","name":"Bash","input":{}}]"#, cwd: folder),
            line("r1", after: "a2", "user", #"[{"type":"tool_result","tool_use_id":"t","content":"ok"}]"#, cwd: folder),
            line("a3", after: "r1", "assistant", #"[{"type":"text","text":"Fixed."}]"#, cwd: folder),
            line("u2", after: "a3", "user", "\"dropped\"", cwd: folder),
            line("u3", after: "a3", "user", "\"thanks\"", cwd: folder),
            line("a4", after: "u3", "assistant", #"[{"type":"text","text":"Any time."}]"#, cwd: folder),
            #"{"type":"last-prompt","lastPrompt":"thanks"}"#,
        ]], folder: folder)
        #expect(try await sessions.read("s", in: folder) == [
            .userMessage(id: "u1", text: "Fix it"), .assistantMessage(id: "a3", text: "Fixed."),
            .turnCompleted(TurnSummary(finalText: "Fixed.", checkpoint: "a3")),
            .userMessage(id: "u3", text: "thanks"), .assistantMessage(id: "a4", text: "Any time."),
            .turnCompleted(TurnSummary(finalText: "Any time.", checkpoint: "a4")),
        ])
        await #expect(throws: ClaudeSessions.NotFound.self) { try await sessions.read("gone", in: folder) }
    }

    // MARK: Codex's threads

    @Test func codexsThreadsLeaveOutParabolicsOwn() async throws {
        let server = try FakeCodex().server
        let found = try await server.sessions(in: URL(filePath: "/tmp"))
        #expect(found.map(\.title) == ["Named", "Fix the parser"])
        #expect(found.map(\.date) == [Date(timeIntervalSince1970: 2_000), Date(timeIntervalSince1970: 1_000)])
        #expect(try await server.history(of: "t-1") == [
            .userMessage(id: "u", text: "Fix it"), .assistantMessage(id: "a", text: "Fixed."),
            .turnCompleted(TurnSummary(finalText: "Fixed.", checkpoint: "turn-a")),
        ])
    }
}
