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
        store.modelOptions = { _ in [ModelOption(id: "small", displayName: "Small"), ModelOption(id: "big", displayName: "Big", isDefault: true)] }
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
    await session.transcript.items.compactMap { if case .user(_, let text) = $0 { text } else { nil } }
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
        #expect(tools.compactMap { $0["name"]?.string } == ["list_agents", "send_message", "read_transcript", "open_pane", "spawn_agent",
                                                           "browser_navigate", "browser_read", "browser_snapshot", "browser_click",
                                                           "browser_type", "browser_eval", "browser_screenshot"])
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
            (.spawnAgent, ["harness": "claude", "prompt": "hi", "folder": "nowhere"],
             "There is no folder at \(app.folder.path)/nowhere."),
            (.spawnAgent, ["harness": "claude", "prompt": "hi", "model": "huge"], "Claude has no model \"huge\". It has small, big."),
        ]
        for (tool, arguments, reason) in calls {
            #expect(try await shim.call(tool, arguments) == "failed: \(reason)")
        }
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
        app.store.arrange { $0.toggleBrowser(of: first.id) }
        let shown = Set(app.store.layout.panes.map(\.content))
        #expect(shown == [.agent(first.id), .diff(folder: app.folder), .agent(second.id),
                          .browser(first.id)], "no pane twice")
        #expect(app.store.layout.focusedID == focused)
        guard case .split(.row, let columns) = app.store.layout.root else { Issue.record("not a row"); return }
        #expect(columns.map(\.panes.count) == [2, 2], "no agent is squeezed while another has a column to itself")
        _ = app.agent()
        #expect(try await shim.call(.openPane, ["kind": "agent", "agent": "Claude 3"])
                == "failed: All 4 panes are in use, so the user has to close one first.")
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
        app.store.arrange { $0.toggleBrowser(of: agent.id) }
        #expect(app.store.layout.panes.map(\.content) == [.agent(agent.id), .browser(agent.id)])
        #expect(app.store.layout.focusedAgent == agent.id)

        let reopened = AgentStore(root: app.root, makeHarness: app.fakes.make)
        #expect(reopened.layout == app.store.layout)
        #expect(reopened.session(agent.id)?.record.browserURL == page)
        app.store.arrange { $0.toggleBrowser(of: agent.id) }
        #expect(app.store.layout == before)

        app.store.arrange { $0.toggleBrowser(of: agent.id); $0.close($0.focusedID) }
        #expect(app.store.layout.panes.map(\.content) == [.browser(agent.id)])
        app.store.arrange { $0.toggleBrowser(of: agent.id) }
        #expect(app.store.layout.panes.map(\.content) == [.agent(agent.id)], "hiding the only pane brings the agent back")
    }

    @Test(arguments: PermissionMode.allCases)
    func aSpawnedAgentStartsItsTaskUnderTheCallersMode(mode: PermissionMode) async throws {
        let app = try Bridged()
        defer { app.close() }
        let caller = app.agent(mode: mode)
        app.store.arrange { $0.show(caller.id) }
        let shim = try app.shim(for: caller)
        #expect(try await shim.call(.spawnAgent, ["harness": "codex", "prompt": "write tests"]).hasPrefix("Started Codex 1 (id "))
        let spawned = try #require(app.store.sessions.last)
        #expect(spawned.record.harness == .codex)
        #expect(spawned.record.model == "big", "the harness's default")
        #expect(spawned.permissionMode == mode)
        #expect(spawned.folder.path == caller.folder.path)
        #expect(await userTexts(spawned) == ["[from Claude 1]: write tests"])
        #expect(app.store.layout.panes.map(\.agent) == [caller.id, spawned.id])

        app.store.preferredModel = { _ in "small" }
        _ = try await shim.call(.spawnAgent, ["harness": "claude", "prompt": "hi"])
        #expect(app.store.sessions.last?.record.model == "small", "the user's default wins")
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
        #expect(server?["env"]?["PARABOLIC_AGENT_ID"] == .string(agent.id.description))
        #expect(value("--allowedTools") == "mcp__parabolic__list_agents,mcp__parabolic__send_message,"
                + "mcp__parabolic__read_transcript,mcp__parabolic__open_pane,"
                + "mcp__parabolic__browser_navigate,mcp__parabolic__browser_read,mcp__parabolic__browser_snapshot,"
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

@Suite struct WorkingTreeDiffTests {
    private func git(_ folder: URL, _ arguments: String...) throws {
        let git = Process()
        git.executableURL = URL(filePath: "/usr/bin/git")
        git.arguments = ["-C", folder.path, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments
        git.standardOutput = FileHandle.nullDevice
        try git.run()
        git.waitUntilExit()
    }

    @Test func itShowsEverythingSinceTheLastCommit() async throws {
        let folder = try temporaryRoot()
        try git(folder, "init", "-q")
        let file = folder.appending(path: "a.txt")
        try "one\n-- two\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await WorkingTreeDiff.load(folder: folder).untracked == ["a.txt"], "a repository with no commits")
        try git(folder, "add", ".")
        #expect(try await WorkingTreeDiff.load(folder: folder).lines.count { $0.kind == .added } == 2)
        try git(folder, "commit", "-qm", "first")
        #expect(try await WorkingTreeDiff.load(folder: folder).isEmpty)

        try "one\nthree\n".write(to: file, atomically: true, encoding: .utf8)
        let diff = try await WorkingTreeDiff.load(folder: folder)
        #expect(diff.lines.filter { $0.kind == .removed }.map(\.text) == ["--- two"], "a removed line that looks like a header")
        #expect(diff.lines.filter { $0.kind == .added }.map(\.text) == ["+three"])
        #expect(diff.lines.first?.kind == .file)
    }

    @Test func aFolderOutsideAnyRepositorySaysSo() async throws {
        let folder = try temporaryRoot()
        await #expect { try await WorkingTreeDiff.load(folder: folder) } throws: { "\($0)".contains("not a git repository") }
    }
}
