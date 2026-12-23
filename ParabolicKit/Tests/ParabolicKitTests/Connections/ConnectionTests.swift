import Foundation
import Testing
@testable import ParabolicKit

struct ConnectionTests {
    private func capture(_ harness: HarnessKind) throws -> [JSONValue] {
        try Fixture.lines("../Connections/\(harness.rawValue).jsonl").map {
            try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
        }
    }

    @Test func claudeStatusAndControls() throws {
        let lines = try capture(.claude)
        func reply(_ i: Int, _ id: String) throws -> JSONValue {
            try #require(try ClaudeControl.connectionReply(lines[i], to: id))
        }
        func rows(_ i: Int) throws -> [Connection] {
            try ClaudeConnectionManager.servers(reply(i, "mcp_status"))
        }
        #expect(try rows(0).first?.status == .connecting)
        #expect(try reply(1, "mcp_reconnect") == [:])
        #expect(try reply(2, "mcp_toggle") == [:])
        #expect(try rows(3).first?.status == .off)
        let connected = try #require(rows(4).first)
        #expect(connected.scope == .local)
        #expect(connected.status == .connected)
        #expect(connected.transport == .stdio(command: "python3"))
        #expect(connected.tools == ["send_message", "spawn_agent"])
        let web = try rows(5)[1]
        #expect(web.status == .failed("NETWORK_UNREACHABLE"))
        #expect(web.secretNames == ["Authorization"])
        #expect(!String(reflecting: web).contains("REDACTED"))
        #expect(try reply(9, "reload_plugins")["commands"]?.array?.first?["name"] == "demo:hello")
        let plugin = try #require(rows(16).first)
        #expect(plugin.scope == .plugin("demo"))
        #expect(plugin.actions.isEmpty)
        let auth = try #require(rows(17).first)
        #expect(auth.status == .needsSignIn)
        #expect(auth.actions.contains(.signIn))
        let url = try Connection.authorizationURL(reply(18, "mcp_authenticate")["authUrl"]?.string)
        #expect(url.host == "example.invalid")
        var parser = ClaudeEventParser()
        #expect(lines[19]["type"] == "command_lifecycle")
        #expect(parser.parse(line: lines[19].compactText).isEmpty)
        #expect(!parser.parse(line: #"{"type":"future_event"}"#).isEmpty)
        // A mod's own words for the user, which the CLI shows as a dim line under its name.
        let log = parser.parse(line: lines[20].compactText)
        #expect(log == [.notice("example: Hello from a mod.")])
    }

    @Test func claudePluginCatalogAndApproval() throws {
        let lines = try capture(.claude)
        let catalog = try ClaudeConnectionManager.plugins(lines[6])
        #expect(catalog.first?.canManage == false)
        #expect(catalog.last?.canInstall == true)
        #expect(catalog.last?.source == "./demo")
        #expect(try ClaudeConnectionManager.plugins(lines[8]).first?.enabled == true)
        #expect(try ClaudeConnectionManager.plugins(lines[11]).first?.enabled == false)
        for i in [7, 10, 12, 13] {
            #expect(try ClaudeConnectionManager.pluginResult(lines[i], key: "demo@example") == nil)
        }
        let command = try #require(ClaudeConnectionManager.plugins(lines[14]).last)
        let challenge = try #require(try ClaudeConnectionManager.pluginResult(lines[15], key: command.key))
        #expect(challenge.command == #"echo "$HOME/example/demo""#)
        #expect(command.source == challenge.command)
        #expect(challenge.sha256 == lines[15]["shownCommand"]?["sha256"]?.string)
        #expect(throws: ConnectionError.rejected) {
            try ClaudeConnectionManager.pluginResult(lines[15], key: "other@example")
        }
        // A refused acceptance asks for the same command again.
        #expect(try ClaudeConnectionManager.pluginResult(lines[21], key: command.key) == challenge)
    }

    @Test func claudeListWaitsForTheAccountsServers() async throws {
        let rows = try await fakeClaudeList(account: true)
        #expect(rows.map(\.name) == ["claude.ai Example", "rocket", "parabolic"])
        let account = try #require(rows.first)
        #expect(account.status == .connected)
        #expect(account.managementURL?.host == "claude.ai")
    }

    @Test func claudeListWithoutAnAccountEndsSoon() async throws {
        let start = ContinuousClock.now
        #expect(try await fakeClaudeList(account: false).map(\.name) == ["rocket", "parabolic"])
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// As the CLI was seen to answer: the account's servers join, pending, a moment after the first reply.
    private func fakeClaudeList(account: Bool) async throws -> [Connection] {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appending(path: "claude")
        try """
            #!/usr/bin/python3
            import json, sys, time
            first = None
            for line in sys.stdin:
                message = json.loads(line)
                body = {}
                if message["request"]["subtype"] == "mcp_status":
                    now = time.monotonic()
                    first = first or now
                    servers = [{"name": "rocket", "status": "connected", "scope": "user"}]
                    if \(account ? "True" : "False") and now - first > 0.2:
                        status = "connected" if now - first > 0.7 else "pending"
                        servers.insert(0, {"name": "claude.ai Example", "status": status, "scope": "claudeai"})
                    body = {"mcpServers": servers}
                print(json.dumps({"type": "control_response", "response": {
                    "subtype": "success", "request_id": message["request_id"], "response": body}}), flush=True)
            """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return try await ClaudeConnectionManager(project: folder, executable: script.path, environment: [:]).list()
    }

    @Test func aListSettlesOnceNothingIsPendingOrNewAndNeverWaitsForever() {
        func body(_ names: [String], _ status: String = "connected") -> JSONValue {
            ["mcpServers": .array(names.map { ["name": .string($0), "status": .string(status)] })]
        }
        func answers(_ steps: [(Duration, JSONValue)]) -> [Bool] {
            let start = ContinuousClock.now
            var wait = ClaudeServerListWait()
            return steps.map { wait.isOver($0.1, at: start + $0.0) }
        }
        #expect(answers([
            (.zero, body(["a"])),
            (.milliseconds(900), body(["a", "b"])),
            (.milliseconds(1100), body(["a", "b"])),
            (.seconds(3), body(["a", "b"], "pending")),
            (.seconds(4), body(["a", "b"]))
        ]) == [false, false, false, false, true])
        #expect(answers([
            (.zero, body(["a"], "pending")),
            (ClaudeServerListWait.limit, body(["a"], "pending"))
        ]) == [false, true])
    }

    @Test func codexConfigStatusAndLogin() throws {
        let lines = try capture(.codex)
        func decode<T: Decodable>(_ id: Int, _ type: T.Type) throws -> T {
            let reply = try #require(lines.first { $0["id"]?.number == Double(id) })
            let decoded = try JSONDecoder().decode(RPCResponse<T>.self, from: Data(reply.compactText.utf8))
            return try #require(decoded.result)
        }
        func row(_ config: Int, _ page: Int) throws -> Connection {
            let rows = try CodexConnectionManager.servers(decode(config, MCPConfiguration.self),
                                                         decode(page, MCPStatusPage.self).data)
            return try #require(rows.first)
        }
        let sample = try row(1, 2)
        #expect(sample.scope == .user)
        #expect(sample.status == .connected)
        #expect(sample.secretNames == ["DEMO"])
        #expect(!String(reflecting: sample).contains("REDACTED"))
        #expect(sample.toolCount == 2)
        #expect(try row(3, 4).status == .off)
        let project = try row(5, 6)
        #expect(project.scope == .project)
        #expect(project.actions.isEmpty)
        let web = try row(7, 8)
        #expect(web.status == .needsSignIn)
        #expect(web.secretNames == ["X-Example"])
        let pluginRows = try CodexConnectionManager.servers(decode(1, MCPConfiguration.self),
                                                           decode(12, MCPStatusPage.self).data)
        #expect(pluginRows.first { $0.name == "plug" }?.scope == .plugin("sample@sample-market"))
        // `codex mcp list` says codex_app is disabled, and doesn't list codex_apps, Codex's own link to ChatGPT.
        let own = try CodexConnectionManager.servers(decode(1, MCPConfiguration.self),
                                                     decode(20, MCPStatusPage.self).data)
        #expect(own.map(\.name) == ["codex_app", "sample", "parabolic"])
        #expect(own.first?.status == .off)
        #expect(own.first?.isOn == false)
        #expect(try decode(14, JSONValue.self)["status"] == "ok")
        #expect(try decode(15, JSONValue.self) == [:])
        #expect(lines[17]["error"]?["data"]?["config_write_error_code"] == "configLayerReadonly")
        let login = try decode(19, JSONValue.self)
        #expect(try Connection.authorizationURL(login["authorizationUrl"]?.string).host == "example.invalid")
    }

    @Test func codexPluginCatalogAndContents() throws {
        let results = try capture(.codex).map { $0["result"] ?? .null }
        let catalog = try CodexConnectionManager.plugins([results[8]])
        #expect(catalog.first?.canInstall == true)
        #expect(catalog.first?.version == "1.0.0")
        let contents = try CodexConnectionManager.contents(results[9])
        #expect(contents.commands == ["sample:demo"])
        #expect(contents.servers == ["plug"])
        let merged = try CodexConnectionManager.plugins([results[8], results[10]])
        #expect(merged.count == 1)
        #expect(merged.first?.enabled == true)
        #expect(try CodexConnectionManager.plugins([results[12]]).first?.enabled == false)
        #expect(results[15]["authPolicy"] == "ON_INSTALL")
        #expect(results[16] == [:])
    }

    @Test func newValuesAndReadOnlyServers() throws {
        let rows = try ClaudeConnectionManager.servers(["mcpServers": .array([
            ["name": "new", "status": "sleeping", "scope": "team", "transport": "pipe"],
            ["name": "cloud", "status": "needs-auth", "scope": "claudeai"],
            ["name": "parabolic", "status": "connected", "scope": "dynamic"]
        ])])
        #expect(rows.map(\.scope) == [.unknown("team"), .account, .builtIn])
        #expect(rows[0].status == .unknown("sleeping"))
        #expect(rows[0].transport == .other("pipe"))
        #expect(rows.allSatisfy { $0.actions.isEmpty })
        // A switch can't show a state nobody knows.
        #expect(rows.map(\.isOn) == [nil, true, true])

        let config = try JSONDecoder().decode(MCPConfiguration.self, from: Data("""
            {"config":{"mcp_servers":{"new":{"command":"example"}}},
             "origins":{"mcp_servers.new.command":{"name":{"type":"team"}}}}
            """.utf8))
        let codex = CodexConnectionManager.servers(config, [["name": "new", "runtimeStatus": "sleeping"]])
        #expect(codex[0].scope == .unknown("team"))
        #expect(codex[0].status == .unknown("sleeping"))
        #expect(codex.last?.scope == .builtIn)
        #expect(codex.allSatisfy { $0.actions.isEmpty })
        // Codex says this one is enabled, so a missing status doesn't make it off.
        #expect(CodexConnectionManager.servers(config, []).first?.status == .unknown("unknown"))
        // A row from nowhere known is neither on nor off.
        #expect(CodexConnectionManager.servers(config, [["name": "other"]]).first { $0.name == "other" }?.isOn == nil)
    }

    @Test func secretsStayInTheRequestBody() throws {
        let url = try #require(URL(string: "https://example.invalid/mcp?key=private"))
        let web = ServerDraft.Transport.http(url, headers: ["X-Token": "private"])
        let draft = ServerDraft(name: "sample", scope: .user, transport: web)
        for kind in HarnessKind.allCases {
            let body = try draft.configuration(for: kind)
            #expect(body[kind == .claude ? "headers" : "http_headers"]?["X-Token"] == "private")
            let display = Connection.Transport(config: body, fallback: "http")
            #expect(!String(reflecting: display).contains("private"))
            for invalid in ["parabolic", "--help", "a.enabled"] {
                #expect(throws: ConnectionError.invalidName) {
                    try ServerDraft(name: invalid, scope: .user, transport: web).configuration(for: kind)
                }
            }
        }
        #expect(throws: ConnectionError.invalidReply) { try Connection.authorizationURL("file:///tmp/example") }
    }
}
