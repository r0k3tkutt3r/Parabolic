import Foundation
import Testing
@testable import ParabolicKit

/// One agent's `parabolic-mcp` process, driven the way a harness drives it.
private actor Shim {
    private let child: ChildProcess
    private var replies: AsyncStream<String>.Iterator
    private var lastID = 0

    init(agent: AgentID, socket: String) throws {
        let binary = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent().appending(path: "parabolic-mcp")
        let access = BridgeAccess(shim: binary.path, socket: socket, agent: agent, agentName: "")
        let child = try ChildProcess.spawn(executable: access.shim, arguments: [], environment: access.environment,
                                           directory: FileManager.default.temporaryDirectory)
        let (lines, sink) = AsyncStream<String>.makeStream()
        Task {
            _ = await child.readUntilExit { sink.yield($0) }
            sink.finish()
        }
        self.child = child
        replies = lines.makeAsyncIterator()
    }

    func request(_ method: String, _ params: JSONValue = .object([:])) async throws -> JSONValue? {
        lastID += 1
        let line: JSONValue = ["jsonrpc": "2.0", "id": .number(Double(lastID)), "method": .string(method), "params": params]
        try child.stdin.write(contentsOf: Data((line.compactText + "\n").utf8))
        var iterator = replies
        let reply = await iterator.next(isolation: self)
        replies = iterator
        guard let reply else { return nil }
        let message = try JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8))
        #expect(message["id"] == .number(Double(lastID)))
        return message["result"] ?? message["error"]
    }

    /// The text a tool answered with, marked if it failed.
    func call(_ tool: BridgeTool, _ arguments: JSONValue = .object([:])) async throws -> String {
        let result = try await request("tools/call", ["name": .string(tool.rawValue), "arguments": arguments])
        guard case .array(let content)? = result?["content"] else { return "no answer" }
        return (result?["isError"] == .bool(true) ? "failed: " : "") + (content.first?["text"]?.string ?? "")
    }

    /// Without waiting for an answer.
    func post(_ message: JSONValue) throws { try child.stdin.write(contentsOf: Data((message.compactText + "\n").utf8)) }

    func nextReply() async throws -> JSONValue? {
        var iterator = replies
        let reply = await iterator.next(isolation: self)
        replies = iterator
        return try reply.map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    func hangUp() { try? child.stdin.close() }
}

private final class BundleToken {}

/// A store with its bridge open. Agents echo what they're sent; "long" starts a turn that the next
/// message ends.
@MainActor private final class Bridged {
    let store: AgentStore
    let fakes: FakeHarnesses
    let folder: URL
    let root: URL

    init() throws {
        // Not the usual temporary folder: a socket's path must fit in 104 bytes.
        root = URL(filePath: "/tmp/pb-\(UUID().uuidString.prefix(8))")
        folder = root.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "long" ? [.status(.working)] : FakeBehavior.echo(text, session)
        }))
        store = AgentStore(root: root, makeHarness: fakes.make)
        store.modelOptions = { _ in [ModelOption(id: "small", displayName: "Small"),
                                       ModelOption(id: "big", displayName: "Big", isDefault: true, efforts: ["low", "high"])] }
        try store.openBridge(shim: URL(filePath: "/unused"))
    }

    func agent(mode: PermissionMode = .default) -> AgentSession {
        store.createAgent(harness: .claude, model: "haiku", folder: folder, permissionMode: mode)
    }

    func shim(for agent: AgentSession) throws -> Shim {
        try Shim(agent: agent.id, socket: root.appending(path: "bridge.sock").path)
    }

    func close() {
        store.shutdown()
        try? FileManager.default.removeItem(at: root)
    }
}

private func userTexts(_ session: AgentSession) async -> [String] {
    await session.transcript.items.compactMap { if case .user(_, let text, _) = $0 { text } else { nil } }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BridgeTests {
    @Test func aHarnessFindsEveryToolThroughTheShim() async throws {
        let app = try Bridged()
        defer { app.close() }
        let shim = try app.shim(for: app.agent())
        let hello = try await shim.request("initialize", ["protocolVersion": "2025-06-18"])
        #expect(hello?["protocolVersion"] == "2025-06-18")
        #expect(hello?["capabilities"]?["tools"] != nil)
        guard case .array(let tools)? = try await shim.request("tools/list")?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.compactMap { $0["name"]?.string } == ["list_agents", "send_message", "read_transcript", "open_pane", "spawn_agent", "rename_session",
                                                           "ready_to_compact", "browser_navigate", "browser_read", "browser_snapshot", "browser_click",
                                                           "browser_type", "browser_eval", "browser_screenshot"])
        let spawn = tools.first { $0["name"] == "spawn_agent" }?["inputSchema"]
        #expect(spawn?["required"] == .array(["harness", "prompt", "effort"]))
        #expect(spawn?["properties"]?["effort"]?["type"] == "string")
        #expect(try await shim.request("resources/list")?["code"] == .number(-32601))
        await shim.hangUp()
    }

    @Test func agentsWriteToEachOther() async throws {
        let app = try Bridged()
        defer { app.close() }
        let first = app.agent(), second = app.agent()
        let a = try app.shim(for: first), b = try app.shim(for: second)
        #expect(try await a.call(.sendMessage, ["to": "claude 2", "text": "what changed?"]) == "Delivered to Claude 2.")
        #expect(await userTexts(second) == ["[from Claude 1]: what changed?"])
        await eventually({ second.status == .idle }, "the message starts a turn")
        #expect(app.fakes.all.first?.calls.withLock { $0.sends } == ["[from Claude 1]: what changed?"])

        #expect(try await b.call(.sendMessage, ["to": .string(first.id.description), "text": "a.txt"]) == "Delivered to Claude 1.")
        #expect(await userTexts(first) == ["[from Claude 2]: a.txt"])
        await eventually({ first.status == .idle }, "the reply starts a turn")
        #expect(try await a.call(.readTranscript, ["agent": "Claude 2"]) == "echo [from Claude 1]: what changed?")
        await a.hangUp()
        await b.hangUp()
    }

    @Test func aBusyAgentGetsTheMessageWhenItsTurnEnds() async throws {
        let app = try Bridged()
        defer { app.close() }
        let first = app.agent(), second = app.agent()
        let shim = try app.shim(for: first)
        second.send("long")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.sends } == ["long"] }, "the turn is running")
        #expect(try await shim.call(.sendMessage, ["to": "Claude 2", "text": "one"]) == "Claude 2 is busy and gets this when its turn ends.")
        _ = try await shim.call(.sendMessage, ["to": "Claude 2", "text": "two"])
        #expect(await userTexts(second) == ["long"], "a message shows once it's delivered")

        second.send("finish")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.sends.count } == 3 && second.status == .idle }, "one turn takes both")
        #expect(app.fakes.all.first?.calls.withLock { $0.sends.last } == "[from Claude 1]: one\n\n[from Claude 1]: two")
        #expect(await userTexts(second) == ["long", "finish", "[from Claude 1]: one", "[from Claude 1]: two"])
        await shim.hangUp()
    }

    @Test func clearingABusyAgentStillDeliversWhatWaited() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        #expect(!agent.deliver(AgentMessage(text: "[from Claude 9]: hi", hops: 0)))
        agent.clear()
        #expect(await userTexts(agent) == ["[from Claude 9]: hi"])
        await eventually({ agent.status == .idle }, "the new session answers it")
    }

    @Test func listingMarksTheCaller() async throws {
        let app = try Bridged()
        defer { app.close() }
        let first = app.agent(), second = app.agent()
        let shim = try app.shim(for: second)
        let listed = try JSONDecoder().decode([JSONValue].self, from: Data(try await shim.call(.listAgents).utf8))
        #expect(listed.map { $0["id"] } == [.string(first.id.description), .string(second.id.description)])
        #expect(listed.map { $0["is_you"] } == [nil, .bool(true)])
        #expect(listed[0] == ["id": .string(first.id.description), "name": "Claude 1", "harness": "claude", "model": "haiku",
                              "status": "idle", "folder": .string(app.folder.path)])
        await shim.hangUp()
    }

    @Test func aCallThatCantWorkSaysWhy() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        let shim = try app.shim(for: agent)
        let calls: [(BridgeTool, JSONValue, String)] = [
            (.sendMessage, ["to": "Bob", "text": "hi"], "No agent is named \"Bob\". list_agents shows them all."),
            (.sendMessage, ["to": "Claude 1", "text": "hi"], "\"Claude 1\" is you."),
            (.sendMessage, ["to": "Claude 1"], "send_message needs `text`."),
            (.openPane, ["kind": "window"], "`kind` must be one of agent, diff, browser, not \"window\"."),
            (.openPane, ["kind": "browser", "url": "file:///etc/passwd"],
             "`url` must be a full http or https address, not \"file:///etc/passwd\"."),
            (.browserNavigate, ["url": "localhost:3000"], "`url` must be a full http or https address, not \"localhost:3000\"."),
            (.browserClick, ["ref": "Save"], "browser_click needs `ref`, a number from browser_snapshot."),
            (.browserType, ["ref": .number(1)], "browser_type needs `text`."),
            (.spawnAgent, ["harness": "claude", "prompt": "hi"], "spawn_agent needs `effort`."),
            (.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "max"],
             "big has no effort level \"max\". It has low, high."),
            (.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "low", "folder": "nowhere"],
             "There is no folder at \(app.folder.path)/nowhere."),
            (.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "low", "model": "huge"],
             "Claude has no model \"huge\". It has small, big."),
        ]
        for (tool, arguments, reason) in calls {
            #expect(try await shim.call(tool, arguments) == "failed: \(reason)")
        }
        #expect(app.store.sessions.map(\.id) == [agent.id], "a refused spawn leaves no agent")
        app.store.removeAgent(agent.id)
        #expect(try await shim.call(.listAgents) == "failed: This agent is no longer in Parabolic.")
        await shim.hangUp()
    }

    @Test func panesOpenBesideTheCallerWithoutTakingFocus() async throws {
        let app = try Bridged()
        defer { app.close() }
        let first = app.agent(), second = app.agent()
        app.store.arrange { $0.show(first.id) }
        let focused = app.store.layout.focusedID
        let shim = try app.shim(for: first)
        _ = try await shim.call(.openPane, ["kind": "diff"])
        _ = try await shim.call(.openPane, ["kind": "agent", "agent": "Claude 2"])
        _ = try await shim.call(.openPane, ["kind": "agent", "agent": "Claude 2"])
        app.store.arrange { $0.toggle(.browser(first.id), beside: first.id) }
        let shown = Set(app.store.layout.panes.map(\.content))
        #expect(shown == [.agent(first.id), .diff(folder: app.folder), .agent(second.id),
                          .browser(first.id)], "no pane twice")
        #expect(app.store.layout.focusedID == focused)
        guard case .split(.row, let columns, _) = app.store.layout.root else { Issue.record("not a row"); return }
        #expect(columns.map(\.panes.count) == [2, 2], "no agent is squeezed while another has a column to itself")
        _ = app.agent()
        app.store.paneRoom = CGSize(width: 600, height: 500)
        #expect(try await shim.call(.openPane, ["kind": "agent", "agent": "Claude 3"])
                == "failed: The window has no room for another pane, so the user has to make it bigger or close one first.")
        app.store.paneRoom = nil
        for _ in 0..<4 { app.store.arrange { $0.split(.row, content: .newChat(folder: nil)) } }
        #expect(try await shim.call(.openPane, ["kind": "agent", "agent": "Claude 3"])
                == "failed: All 8 panes are in use, so the user has to close one first.")
        await shim.hangUp()
    }

    @Test func browserToolsActOnTheCallersOwnBrowserAndMoveNoPane() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent(), page = URL(string: "http://localhost:3000")!
        app.store.arrange { $0.show(agent.id) }
        let before = app.store.layout
        let shim = try app.shim(for: agent)
        #expect(try await shim.call(.browserRead) == "failed: Browsers aren't available.")
        var asked: [BrowserAction] = []
        app.store.browse = { caller, action async throws(BridgeError) in
            #expect(caller == agent.id)
            asked.append(action)
            if action == .screenshot { throw BridgeError("No film.") }
            return "done \(asked.count)"
        }
        let calls: [(BridgeTool, JSONValue, BrowserAction)] = [
            (.openPane, ["kind": "browser", "url": "http://localhost:3000"], .navigate(page)),
            (.browserNavigate, ["url": "http://localhost:3000"], .navigate(page)),
            (.browserRead, .object([:]), .read), (.browserSnapshot, .object([:]), .snapshot),
            (.browserClick, ["ref": .number(3)], .click(ref: 3)), (.browserClick, ["ref": "3"], .click(ref: 3)),
            (.browserType, ["ref": .number(4), "text": "hi\n"], .type(ref: 4, text: "hi\n")),
            (.browserType, ["ref": .number(4), "text": ""], .type(ref: 4, text: "")),
            (.browserEval, ["js": "1 + 1"], .eval("1 + 1")),
        ]
        for (index, (tool, arguments, _)) in calls.enumerated() {
            #expect(try await shim.call(tool, arguments) == "done \(index + 1)")
        }
        #expect(try await shim.call(.browserScreenshot) == "failed: No film.")
        #expect(asked == calls.map(\.2) + [.screenshot])
        #expect(app.store.layout == before)
        await shim.hangUp()
    }

    @Test func theUserShowsAndHidesAnAgentsBrowser() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent(), page = URL(string: "http://localhost:4000")!
        app.store.arrange { $0.show(agent.id) }
        let before = app.store.layout
        agent.remember(page: page)
        app.store.arrange { $0.toggle(.browser(agent.id), beside: agent.id) }
        #expect(app.store.layout.panes.map(\.content) == [.agent(agent.id), .browser(agent.id)])
        #expect(app.store.layout.focusedAgent == agent.id)

        let reopened = AgentStore(root: app.root, makeHarness: app.fakes.make)
        #expect(reopened.layout == app.store.layout)
        #expect(reopened.session(agent.id)?.record.browserURL == page)
        app.store.arrange { $0.toggle(.browser(agent.id), beside: agent.id) }
        #expect(app.store.layout == before)

        app.store.arrange { $0.toggle(.browser(agent.id), beside: agent.id); $0.close($0.focusedID) }
        #expect(app.store.layout.panes.map(\.content) == [.browser(agent.id)])
        app.store.arrange { $0.toggle(.browser(agent.id), beside: agent.id) }
        #expect(app.store.layout.panes.map(\.content) == [.agent(agent.id)], "hiding the only pane brings the agent back")
    }

    @Test(arguments: PermissionMode.allCases)
    func aSpawnedAgentStartsItsTaskUnderTheCallersMode(mode: PermissionMode) async throws {
        let app = try Bridged()
        defer { app.close() }
        let caller = app.agent(mode: mode)
        app.store.arrange { $0.show(caller.id) }
        let shim = try app.shim(for: caller)
        #expect(try await shim.call(.spawnAgent, ["harness": "codex", "prompt": "write tests", "effort": "high"])
            .hasPrefix("Started Codex 1 (id "))
        let spawned = try #require(app.store.sessions.last)
        #expect(spawned.record.harness == .codex)
        #expect(spawned.record.model == "big", "the harness's default")
        #expect(spawned.permissionMode == (HarnessKind.codex.permissionModes.contains(mode) ? mode : .default),
                "Codex has no accept-edits mode, so it asks first")
        #expect(spawned.folder.path == caller.folder.path)
        #expect(await userTexts(spawned) == ["[from Claude 1]: write tests"])
        #expect(app.store.layout.panes.map(\.agent) == [caller.id, spawned.id])

        app.store.preferredModel = { _ in "small" }
        _ = try await shim.call(.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "low"])
        #expect(app.store.sessions.last?.record.model == "small", "the user's default wins")
        await shim.hangUp()
    }

    @Test func aSpawnedAgentRunsAtTheEffortItsCallerChose() async throws {
        let app = try Bridged()
        defer { app.close() }
        let shim = try app.shim(for: app.agent())
        let started = try await shim.call(.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "high"])
        #expect(started.contains(" on big at high effort in "))
        #expect(app.store.sessions.last?.record.effort == "high")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.starts.first?.effort } == "high" }, "its first turn runs at that effort")

        let plain = try await shim.call(.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "high", "model": "small"])
        #expect(plain.contains(" on small, which has no effort levels, in "))
        #expect(app.store.sessions.last?.record.effort == nil)

        app.store.modelOptions = { _ in [] }
        _ = try await shim.call(.spawnAgent, ["harness": "claude", "prompt": "hi", "effort": "high", "model": "unlisted"])
        #expect(app.store.sessions.last?.record.effort == "high", "without a model list to check against, the choice stands")
        await shim.hangUp()
    }

    @Test func everyAgentStartsKnowingTheBridgeAndItsOwnID() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("hi")
        await eventually({ agent.status == .idle }, "turn finishes")
        let config = try #require(app.fakes.all.first?.calls.withLock { $0.starts.first })
        let arguments = ClaudeHarness.arguments(for: config)
        func value(_ flag: String) -> String { arguments.firstIndex(of: flag).map { arguments[$0 + 1] } ?? "" }
        let server = try JSONDecoder().decode(JSONValue.self, from: Data(value("--mcp-config").utf8))["mcpServers"]?["parabolic"]
        #expect(server?["command"] == "/unused")
        #expect(server?["timeout"] == .number(86_400_000), "milliseconds; a call can wait for the user")
        let codex = CodexHarness.overrides(try #require(config.bridge))["mcp_servers.parabolic"]
        #expect(codex?["tool_timeout_sec"] == .number(86_400))
        #expect(server?["env"]?["PARABOLIC_AGENT_ID"] == .string(agent.id.description))
        #expect(value("--allowedTools") == "mcp__parabolic__list_agents,mcp__parabolic__send_message,"
                + "mcp__parabolic__read_transcript,mcp__parabolic__open_pane,mcp__parabolic__rename_session,"
                + "mcp__parabolic__ready_to_compact,mcp__parabolic__browser_navigate,mcp__parabolic__browser_read,mcp__parabolic__browser_snapshot,"
                + "mcp__parabolic__browser_click,mcp__parabolic__browser_type,mcp__parabolic__browser_eval,"
                + "mcp__parabolic__browser_screenshot,Read(/\(BrowserAction.screenshots(of: agent.id).path)/**)",
                "spawn_agent has to ask, and its own screenshots are outside its folder")
        let instructions = value("--append-system-prompt")
        #expect(instructions.contains("\"Claude 1\" (agent id \(agent.id))"))
        #expect(BridgeTool.allCases.allSatisfy { instructions.contains($0.rawValue) })
    }

    @Test func aCrashedHarnessDoesntTakeWaitingMessagesWithIt() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.sends } == ["long"] }, "the turn is running")
        agent.deliver(AgentMessage(text: "[from Claude 9]: hi", hops: 0))
        app.fakes.all[0].crash()
        await eventually({ app.fakes.all.count == 2 && agent.status == .idle }, "a new harness takes the turn")
        #expect(app.fakes.all.last?.calls.withLock { $0.sends } == ["[from Claude 9]: hi"])
        #expect(app.fakes.all[0].calls.withLock { $0.sends } == ["long"])
    }

    @Test func messagesStillWaitingAtQuitArriveOnTheNextLaunch() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        agent.deliver(AgentMessage(text: "[from Claude 9]: hi", hops: 0))
        app.store.shutdown()

        let relaunched = AgentStore(root: app.root, makeHarness: app.fakes.make)
        let restored = try #require(relaunched.session(agent.id))
        #expect(await userTexts(restored) == ["long"])
        try relaunched.openBridge(shim: URL(filePath: "/unused"))
        await eventually({ restored.status == .idle && restored.record.inbox == nil }, "its turn runs")
        #expect(await userTexts(restored) == ["long", "[from Claude 9]: hi"])
        relaunched.shutdown()
    }

    @Test func aFileLeftByACrashIsReplacedButARunningAppsBridgeIsNot() throws {
        let app = try Bridged()
        let path = app.root.appending(path: "bridge.sock").path
        #expect(throws: POSIXError(.EADDRINUSE)) { try app.store.openBridge(shim: URL(filePath: "/unused")) }
        app.store.shutdown()
        try Data().write(to: URL(filePath: path))
        try app.store.openBridge(shim: URL(filePath: "/unused"))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600, "only this user may connect")
        app.store.shutdown()
        #expect(!FileManager.default.fileExists(atPath: path))
        app.close()
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentNameTests {
    private func rename(_ agent: AgentSession, _ name: String, in app: Bridged) async throws -> String {
        try await app.store.perform(BridgeCall(tool: "rename_session", arguments: ["name": .string(name)]), for: agent.id)
    }

    private func reopened(_ agent: AgentSession, in app: Bridged) throws -> AgentSession {
        try #require(AgentStore(root: app.root, makeHarness: app.fakes.make).session(agent.id))
    }

    @Test func anAgentNamesItselfAndItsSessionWithoutACard() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        let shim = try app.shim(for: agent)
        #expect(try await shim.call(.renameSession, ["name": "Fix login redirect"]) == "This conversation is now named \"Fix login redirect\".")
        #expect(agent.record.name == "Fix login redirect")
        #expect(agent.status == .working, "nothing to approve")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.actions } == [.rename("Fix login redirect")] }, "the harness hears it")
        #expect(try await shim.call(.renameSession, ["name": "Write docs"]) == "This conversation is now named \"Write docs\".",
                "it may change its own name")
        #expect(try reopened(agent, in: app).record.nameSource == .agent)
        await shim.hangUp()
    }

    @Test(arguments: ["Mine", "Claude 1"]) func anAgentCantReplaceANameTheUserTyped(name: String) async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.rename(name)
        #expect(try await rename(agent, "Other", in: app) == "The user named this agent \"\(name)\", so it keeps that name.")
        #expect(agent.record.name == name)
        #expect(try reopened(agent, in: app).record.nameSource == .user)
        agent.clear()
        #expect(agent.record.nameSource == .user, "clearing doesn't undo the user's choice")
    }

    @Test func theUserCanReplaceAnAgentsName() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        _ = try await rename(agent, "Fix login", in: app)
        agent.rename("Fix login")
        #expect(agent.record.nameSource == .user, "keeping the agent's name makes it the user's")
    }

    @Test(arguments: [("Claude 5", NameSource.automatic), ("Codex 12", .automatic), ("Claude", .user), ("Claude 5 (fork)", .user),
                      ("Claude five", .user), ("Parser work", .user), ("Claude 05", .user)])
    func aRecordFromBeforeNamesHadASource(name: String, source: NameSource) throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.rename(name)
        let file = app.root.appending(path: "workspaces.json")
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var agents = try #require(saved["agents"] as? [[String: Any]])
        #expect(agents[0].removeValue(forKey: "nameSource") as? String == "user")
        agents[0]["earlierNames"] = nil
        saved["agents"] = agents
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        #expect(try reopened(agent, in: app).record.nameSource == source)
    }

    @Test func clearingLetsTheNextTaskNameTheAgent() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent(), other = app.agent()
        _ = try await rename(agent, "Fix login", in: app)
        agent.clear()
        #expect(agent.record.name == "Fix login" && agent.record.nameSource == .automatic, "the old name stays until then")
        _ = try await rename(agent, "Add tests", in: app)
        #expect(try await app.store.perform(.sendMessage(to: "Fix login", text: "hi"), for: other.id) == "Delivered to Add tests.")
        await #expect(throws: BridgeError.self, "a name from before the clear is gone") {
            try await app.store.perform(.sendMessage(to: "Claude 1", text: "hi"), for: other.id)
        }
    }

    @Test func aForkIsNamedByItsOwnAgentUnlessTheUserNamedTheSource() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        #expect(app.store.fork(agent.id)?.record.nameSource == .automatic)
        _ = try await rename(agent, "Fix login", in: app)
        let fork = try #require(app.store.fork(agent.id))
        #expect(fork.record.name == "Fix login (fork)" && fork.record.nameSource == .automatic)
        #expect(try await rename(fork, "Try OAuth", in: app) == "This conversation is now named \"Try OAuth\".")
        agent.rename("Mine")
        #expect(app.store.fork(agent.id)?.record.nameSource == .user)
    }

    @Test func aNameIsOneShortLineThatNoOtherAgentHas() async throws {
        let app = try Bridged()
        defer { app.close() }
        let first = app.agent(), second = app.agent(), third = app.agent()
        _ = try await rename(first, "  Fix\nlogin   redirect ", in: app)
        #expect(first.record.name == "Fix login redirect")
        #expect(try await rename(second, "fix login redirect", in: app) == "This conversation is now named \"fix login redirect 2\".")
        #expect(try await rename(third, "Fix login redirect", in: app) == "This conversation is now named \"Fix login redirect 3\".")
        #expect(try await rename(third, "Claude 1", in: app) == "This conversation is now named \"Claude 1 2\".",
                "messages to Claude 1 are still the first agent's")
        _ = try await rename(first, String(repeating: "a", count: 39) + " bcd", in: app)
        #expect(first.record.name == String(repeating: "a", count: 39), "cut at 40, with no space left at the end")
        await #expect(throws: BridgeError("rename_session needs `name`.")) { _ = try await rename(first, " \n ", in: app) }
    }

    @Test func aMessageToAnEarlierNameStillArrives() async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent(), target = app.agent()
        for name in ["Fix login", "Add tests"] { _ = try await rename(target, name, in: app) }
        let relaunched = AgentStore(root: app.root, makeHarness: app.fakes.make)
        for name in ["claude 2", "Fix login", "Add tests"] {
            #expect(try await relaunched.perform(.sendMessage(to: name, text: "hi"), for: sender.id).contains("Add tests"))
        }
        #expect(app.agent().record.name == "Claude 3", "a new agent doesn't take a name still in use")
        relaunched.shutdown()
    }

    @Test func aCurrentNameWinsAndASharedEarlierOneNeedsAnID() async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent(), first = app.agent(), second = app.agent()
        first.rename("Shared")
        first.rename("One")
        second.rename("Shared")
        #expect(try await app.store.perform(.sendMessage(to: "Shared", text: "hi"), for: sender.id) == "Delivered to Shared.")
        #expect(await userTexts(second) == ["[from Claude 1]: hi"])
        second.rename("Two")
        await #expect(throws: BridgeError("2 agents are named \"Shared\". Use an id from list_agents.")) {
            try await app.store.perform(.sendMessage(to: "Shared", text: "hi"), for: sender.id)
        }
    }

    @Test func turnedOffNewConnectionsDontHearOfItAndOldOnesAreRefused() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        let before = try #require(app.store.bridgeAccess(for: agent.record))
        #expect(before.instructions.contains("Name this conversation"))

        app.store.letsAgentsRename = { false }
        let access = try #require(app.store.bridgeAccess(for: agent.record))
        #expect(!access.instructions.contains("Name this conversation") && !access.instructions.contains("rename_session"))
        let config = AgentConfig(agentID: agent.id, folder: app.folder, model: "haiku", resume: nil, bridge: access)
        #expect(!ClaudeHarness.arguments(for: config).contains { $0.contains("rename_session") })
        let shim = try app.shim(for: agent)
        #expect(try await shim.request("tools/list")?.compactText.contains("rename_session") == false)
        #expect(try await shim.call(.renameSession, ["name": "Fix login"])
                == "failed: The user doesn't let agents name their conversations, so this one stays \"Claude 1\".")
        #expect(agent.record.name == "Claude 1")
        await shim.hangUp()
    }
}

/// The cards Parabolic raises itself, for what a call would do rather than which tool it is.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BridgePermissionTests {
    private func pending(_ agent: AgentSession) -> Approval? {
        agent.transcript.items.lazy.compactMap { if case .approval(let card) = $0, card.state == .pending { card.approval } else { nil } }.first
    }

    private func cards(_ agent: AgentSession) -> [ApprovalCard.State] {
        agent.transcript.items.compactMap { if case .approval(let card) = $0 { card.state } else { nil } }
    }

    private func asked(_ agent: AgentSession) async throws -> Approval {
        await eventually({ pending(agent) != nil }, "a card appears")
        return try #require(pending(agent))
    }

    private let message: JSONValue = ["to": "Claude 2", "text": "delete it"]

    @Test func aMessageToALooserAgentWaitsForTheUser() async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent(), target = app.agent(mode: .auto)
        var alerts: [AgentAlert] = []
        app.store.onAlert = { alerts.append($0) }
        sender.send("long")
        let shim = try app.shim(for: sender)

        async let denied = shim.call(.sendMessage, message)
        let card = try await asked(sender)
        #expect(card.request == "To Claude 2, in “Auto mode”\n\ndelete it")
        #expect(card.grant?.words == "Messages to Claude 2 while it’s in “Auto mode”, until you clear this conversation or quit Parabolic")
        #expect(sender.status == .awaitingApproval)
        #expect(alerts.map(\.kind) == [.approval])
        #expect(await userTexts(target).isEmpty)
        sender.respond(to: card.id, .deny)
        #expect(try await denied == "failed: The user didn't allow this message to Claude 2.")
        #expect(sender.status == .working)

        for decision in [ApprovalDecision.allowOnce, .allowForSession] {
            async let sent = shim.call(.sendMessage, message)
            sender.respond(to: try await asked(sender).id, decision)
            #expect(try await sent.contains("Claude 2"))
        }
        _ = try await shim.call(.sendMessage, message)
        #expect(cards(sender) == [.decided(.deny), .decided(.allowOnce), .decided(.allowForSession)], "the last one didn't ask")
        #expect(app.fakes.all.first?.calls.withLock { $0.responses.isEmpty } == true, "the CLI never hears of these cards")
        await shim.hangUp()
    }

    @Test(arguments: [(PermissionMode.default, PermissionMode.default), (.auto, .auto), (.auto, .default), (.acceptEdits, .plan)])
    func aMessageToAnAgentNoLooserGoesAtOnce(sender: PermissionMode, target: PermissionMode) async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent(mode: sender)
        _ = app.agent(mode: target)
        agent.send("long")
        let shim = try app.shim(for: agent)
        #expect(try await shim.call(.sendMessage, message) == "Delivered to Claude 2.")
        await shim.hangUp()
    }

    enum End: CaseIterable { case stop, turnEnds, crash, clear, targetRemoved, removed }

    @Test(arguments: End.allCases) func aCallDoesntOutliveItsCard(end: End) async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent(), target = app.agent(mode: .auto)
        sender.send("long")
        await eventually({ app.fakes.all.first?.calls.withLock { $0.sends.count } == 1 }, "the turn is running")
        let shim = try app.shim(for: sender)
        async let answer = shim.call(.sendMessage, message)
        let card = try await asked(sender)
        let lapsed = "failed: Messaging Claude 2 needs the user's permission, and they didn't answer."
        switch end {
        case .stop: sender.interrupt()
        case .turnEnds: app.fakes.all[0].report(.turnCompleted(TurnSummary(finalText: "", interrupted: true)))
        case .crash: app.fakes.all[0].crash()
        case .clear: sender.clear()
        case .removed: app.store.removeAgent(sender.id)
        case .targetRemoved:
            app.store.removeAgent(target.id)
            sender.respond(to: card.id, .allowOnce)
        }
        #expect(try await answer == (end == .targetRemoved ? "failed: Claude 2 is no longer in Parabolic." : lapsed))
        #expect(pending(sender) == nil)
        #expect(await userTexts(target).isEmpty)
        await shim.hangUp()
    }

    @Test func aCallTheCLIGivesUpOnTakesItsCardDownAndHoldsUpNothingElse() async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent(), target = app.agent(mode: .auto)
        sender.send("long")
        let shim = try app.shim(for: sender)
        try await shim.post(["jsonrpc": "2.0", "id": "a", "method": "tools/call", "params": ["name": "send_message", "arguments": message]])
        _ = try await asked(sender)
        try await shim.post(["jsonrpc": "2.0", "id": "b", "method": "ping"])
        #expect(try await shim.nextReply()?["id"] == "b", "a card doesn't make the server look dead")

        try await shim.post(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": "a"]])
        await eventually({ cards(sender) == [.expired] }, "the card is taken down")
        #expect(sender.status == .working)
        try await shim.post(["jsonrpc": "2.0", "id": "c", "method": "tools/call", "params": ["name": "list_agents", "arguments": .object([:])]])
        #expect(try await shim.nextReply()?["id"] == "c", "the next call goes on")
        #expect(await userTexts(target).isEmpty)
        await shim.hangUp()
    }

    @Test func aCardLeftOpenAtQuitIsOverOnTheNextLaunch() async throws {
        let app = try Bridged()
        defer { app.close() }
        let sender = app.agent()
        _ = app.agent(mode: .auto)
        sender.send("long")
        let call = Task { try await sender.askToMessage(app.store.sessions[1], "hi") }
        _ = try await asked(sender)
        let relaunched = AgentStore(root: app.root, makeHarness: app.fakes.make)
        let restored = try #require(relaunched.session(sender.id))
        #expect(cards(restored) == [.expired])
        #expect(restored.status == .idle)
        sender.interrupt()
        _ = await call.result
    }

    private let page = URL(string: "https://www.example.com/a")!

    @Test(arguments: PermissionMode.allCases) func onlyAutoModeBrowsesUnasked(mode: PermissionMode) throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent(mode: mode)
        #expect(agent.allowsBrowsing(page) == (mode == .auto))
        #expect(agent.allowsBrowsing(URL(string: "http://localhost:3000")!))
    }

    @Test func aSiteIsAskedAboutOnceASession() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        func browse(_ url: URL, _ decision: ApprovalDecision) async throws -> Approval {
            async let done: Void = agent.askToBrowse(.navigate(url), on: url)
            let card = try await asked(agent)
            agent.respond(to: card.id, decision)
            try await done
            return card
        }
        let card = try await browse(page, .allowForSession)
        #expect(card.request == "Open https://www.example.com/a")
        #expect(card.grant?.words == "Its browser on example.com, until you clear this conversation or quit Parabolic")
        #expect(agent.allowsBrowsing(URL(string: "http://example.com:8080/b")!))
        #expect(!agent.allowsBrowsing(URL(string: "https://mail.example.com")!))

        let other = URL(string: "https://other.test/")!
        _ = try await browse(other, .allowOnce)
        agent.remember(page: other)
        #expect(agent.allowsBrowsing(other.appending(path: "next")), "as long as it stays there")
        agent.remember(page: page)
        #expect(!agent.allowsBrowsing(other))
        #expect(agent.allowsBrowsing(page))
        await #expect(throws: BridgeError("The user didn't allow your browser to use other.test.")) { _ = try await browse(other, .deny) }

        agent.clear()
        #expect(!agent.allowsBrowsing(page), "a new conversation starts over")
        await #expect(throws: BridgeError.self, "nobody could take the card down between turns") {
            try await agent.askToBrowse(.read, on: page)
        }
        #expect(pending(agent) == nil)
    }

    @Test func aCardShowsWhatWouldRunOrBeTyped() async throws {
        let app = try Bridged()
        defer { app.close() }
        let agent = app.agent()
        agent.send("long")
        for (action, shown) in [(BrowserAction.eval("fetch('/x')"), "fetch('/x')"), (.type(ref: 2, text: "secret"), "secret"), (.read, "Read the page on example.com")] {
            let call = Task { try await agent.askToBrowse(action, on: page) }
            let card = try await asked(agent)
            #expect(card.request.contains(shown) && card.request.contains(page.absoluteString))
            agent.respond(to: card.id, .deny)
            _ = await call.result
        }
    }
}

@Suite struct WebSiteTests {
    @Test(arguments: [
        ("http://localhost:3000", true), ("http://app.localhost", true), ("http://127.0.0.1", true), ("http://127.8.9.1:80", true),
        ("http://[::1]:8080/", true), ("http://LOCALHOST.", true), ("https://localhost.example.com", false), ("http://127.0.0.1.nip.io", false),
        ("http://0.0.0.0", false), ("http://192.168.1.4", false), ("http://localhost@example.com", false), ("http://[::ffff:8.8.8.8]", false),
    ]) func whatIsOnThisMac(address: String, isLocal: Bool) throws {
        let url = try #require(URL(string: address))
        #expect(WebSite(url)?.isOnThisMac == isLocal)
    }

    @Test func oneSiteIsOneHostName() {
        func site(_ address: String) -> WebSite? { URL(string: address).flatMap(WebSite.init) }
        #expect(site("https://www.Example.com:8443/a?b") == site("http://example.com"))
        #expect(site("https://a.github.io") != site("https://b.github.io"))
        #expect(site("blob:https://example.com/1-2") == site("https://example.com"))
        #expect(site("about:blank") == nil)
    }
}

@Suite struct BridgeTranscriptTests {
    @Test func bothHarnessesShowTheSameCards() throws {
        for events in [try Fixture.claudeEvents("mcp.jsonl"), try CodexFixture.events("mcp.jsonl", folder: "/tmp")] {
            let cards = Transcript(replaying: events).items.compactMap { item -> ToolCard? in
                if case .tool(let card) = item, card.call.name != "ToolSearch" { card } else { nil }
            }
            #expect(cards.map { OutputFilter.title(of: $0).name } == ["Send message", "Send message", "Spawn agent"])
            #expect(cards.map(\.call.summary) == ["Claude 1: hi", "nobody: hi", "claude: hi"])
            #expect(cards.map { $0.result?.output } == ["Delivered.", "No agent is named nobody.", "Started."])
            #expect(cards.map { $0.result?.isError } == [false, true, false])

            let asked = events.compactMap { if case .approvalRequested(let approval) = $0 { approval } else { nil } }
            #expect(asked.map(\.tool) == ["Spawn agent"])
            #expect(asked.map(\.detail) == ["harness: claude\nprompt: hi"])
            #expect(!events.contains { if case .unknown = $0 { true } else { false } })
        }
    }
}

@Suite struct MCPCardTests {
    @Test func anotherServersToolNamesItsServer() {
        #expect(ToolSummary.mcpTitle("mcp__prod__run_query") == "prod: Run query")
        #expect(ToolSummary.mcpTitle("mcp__parabolic__send_message") == "Send message")
        #expect(ToolSummary.mcpTitle("Bash") == nil)
    }

    @Test func anImageResultIsNamedNotDumped() throws {
        var parser = CodexEventParser()
        let line = try #require(CodexLine(#"""
        {"method":"item/completed","params":{"threadId":"t","turnId":"u","item":{"type":"mcpToolCall","id":"m","server":"s","tool":"shot","status":"completed","arguments":{},"result":{"content":[{"type":"text","text":"ok"},{"type":"image","data":"AAAA","mimeType":"image/png"}]}}}}
        """#))
        #expect(parser.parse(line) == [.toolFinished(id: "m", result: ToolResult(output: "ok\n[image]", isError: false))])
    }
}
