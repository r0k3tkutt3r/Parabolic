import Darwin
import Foundation

/// Decides when `mcp_status` has told everything. Claude adds the servers of a claude.ai account a
/// moment after the session starts, all at once and still pending, and nothing says whether they are
/// yet to come. Until then a list without them looks finished, so it has to stay the same for a while.
struct ClaudeServerListWait {
    /// They were seen to follow 0.1 to 0.2 seconds after the first reply.
    static let quiet = Duration.seconds(1)
    /// For a server that stays pending. It then shows as connecting.
    static let limit = Duration.seconds(8)

    private var first: ContinuousClock.Instant?
    private var changed: ContinuousClock.Instant?
    private var names: Set<String> = []

    mutating func isOver(_ body: JSONValue, at now: ContinuousClock.Instant) -> Bool {
        let servers = body["mcpServers"]?.array ?? []
        let names = Set(servers.compactMap { $0["name"]?.string })
        if changed == nil || names != self.names { changed = now }
        self.names = names
        let first = first ?? now
        self.first = first
        if now - first >= Self.limit { return true }
        return !servers.contains { $0["status"] == "pending" } && now - (changed ?? now) >= Self.quiet
    }
}

public struct ClaudeConnectionManager: ConnectionManager {
    public let harness = HarnessKind.claude
    public let scopes: [Connection.Scope] = [.local, .project, .user]
    public let serverChangesApplyLive = false
    private let project: URL
    private let executable: String?
    private let environment: [String: String]
    private let ledger: ProcessLedger

    public init(project: URL) {
        self.init(project: project, executable: LoginEnvironment.which("claude"),
                  environment: ClaudeHarness.environment, ledger: ProcessLedger(file: AgentStore.defaultRoot.appending(path: "pids")))
    }

    init(project: URL, executable: String?, environment: [String: String], ledger: ProcessLedger? = nil) {
        self.project = project
        self.executable = executable
        self.environment = environment
        self.ledger = ledger ?? ProcessLedger(file: project.appending(path: "pids"))
    }

    public func list() async throws -> [Connection] {
        try Self.servers(await control("mcp_status"))
    }

    static func servers(_ body: JSONValue) throws -> [Connection] {
        guard let entries = body["mcpServers"]?.array else { throw ConnectionError.invalidReply }
        let rows = try entries.map { item -> Connection in
            guard let name = item["name"]?.string, let status = item["status"]?.string else {
                throw ConnectionError.invalidReply
            }
            let config = item["config"] ?? [:]
            let raw = item["scope"]?.string ?? "unknown"
            let scope: Connection.Scope
            if name.hasPrefix("plugin:"), let plugin = name.split(separator: ":").dropFirst().first {
                scope = .plugin(String(plugin))
            } else {
                scope = .init(raw)
            }
            return Connection(harness: .claude, name: name, scope: scope,
                              transport: .init(config: config, fallback: item["transport"]?.string ?? "unknown"),
                              status: .init(status, failure: item["error_code"]?.string),
                              tools: item["tools"]?.array?.compactMap { $0["name"]?.string }.sorted(),
                              secretNames: (config["headers"] ?? config["env"])?.keys ?? [])
        }
        return Connection.includingBridge(rows, harness: .claude)
    }

    public func secretNames(for server: Connection) async throws -> [String] {
        guard server.harness == harness, server.scope.writableName != nil,
              case .stdio = server.transport else { return server.secretNames }
        // mcp_status omits stdio environment variables entirely.
        let text = try await run(["mcp", "get", server.name])
        return text.split(separator: "\n").compactMap { line in
            guard let match = line.wholeMatch(of: /\s+([A-Za-z_][A-Za-z0-9_]*)=\[REDACTED\]/) else { return nil }
            return String(match.1)
        }.sorted()
    }

    public func add(_ draft: ServerDraft) async throws {
        guard let scope = draft.scope.writableName else { throw ConnectionError.unsupported }
        let data = try ClaudeControl.encode(draft.configuration(for: harness))
        _ = try await run(["mcp", "add-json", draft.name, "-", "--scope", scope], input: data)
    }

    public func remove(_ server: Connection) async throws {
        try require(.remove, for: server)
        guard let scope = server.scope.writableName else { throw ConnectionError.unsupported }
        _ = try await run(["mcp", "remove", server.name, "--scope", scope])
    }

    public func setEnabled(_ enabled: Bool, for server: Connection) async throws {
        try require(.toggle, for: server)
        _ = try await control("mcp_toggle", name: server.name, enabled: enabled)
    }

    public func reconnect(_ server: Connection) async throws {
        try require(.reconnect, for: server)
        _ = try await control("mcp_reconnect", name: server.name)
    }

    public func signIn(_ server: Connection) async throws -> URL {
        try require(.signIn, for: server)
        // Claude owns the callback listener. Return the URL while it waits for the browser.
        let (urls, sink) = AsyncThrowingStream<URL, Error>.makeStream()
        let login = Task {
            do {
                _ = try await control("mcp_authenticate", name: server.name, login: sink)
                sink.finish()
            } catch { sink.finish(throwing: error) }
        }
        var iterator = urls.makeAsyncIterator()
        guard let url = try await iterator.next() else {
            login.cancel()
            throw ConnectionError.rejected
        }
        return url
    }

    public func plugins() async throws -> [ConnectionPlugin] {
        let text = try await run(["plugin", "list", "--json", "--available"])
        return try Self.plugins(JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
    }

    static func plugins(_ body: JSONValue) throws -> [ConnectionPlugin] {
        guard let installed = body["installed"]?.array, let available = body["available"]?.array else {
            throw ConnectionError.invalidReply
        }
        return (installed + available).compactMap { item in
            let present = item["id"] != nil
            guard let key = (item["id"] ?? item["pluginId"])?.string else { return nil }
            let parts = key.split(separator: "@", maxSplits: 1)
            guard let name = parts.first else { return nil }
            let marketplace = item["marketplaceName"]?.string ?? (parts.count == 2 ? String(parts[1]) : "")
            let source = item["source"]
            return ConnectionPlugin(harness: .claude, name: String(name), marketplace: marketplace,
                                    version: item["version"]?.string, scope: .init(item["scope"]?.string ?? "user"),
                                    installed: present, enabled: item["enabled"] == .bool(true),
                                    source: source?.string ?? source?["command"]?.string ?? source?["repo"]?.string,
                                    canInstall: !present && marketplace != "builtin", key: key, marketplacePath: nil)
        }
    }

    public func contents(of plugin: ConnectionPlugin) async throws -> PluginContents? {
        // Claude's catalog has no pre-install inventory. Report only explicitly declared components.
        nil
    }

    public func install(_ plugin: ConnectionPlugin, accepting hash: String?) async throws -> PluginCommand? {
        try await change("install", plugin, hash: hash)
    }

    public func setEnabled(_ enabled: Bool, for plugin: ConnectionPlugin) async throws {
        _ = try await change(enabled ? "enable" : "disable", plugin)
    }

    public func uninstall(_ plugin: ConnectionPlugin) async throws {
        _ = try await change("uninstall", plugin)
    }

    private func change(_ verb: String, _ plugin: ConnectionPlugin, hash: String? = nil) async throws -> PluginCommand? {
        guard plugin.harness == harness, let scope = plugin.scope.writableName, !plugin.key.hasPrefix("-"),
              verb == "install" ? plugin.canInstall : plugin.canManage else { throw ConnectionError.unsupported }
        var args = ["plugin", verb, plugin.key, "--scope", scope, "--json"]
        if let hash {
            guard hash.wholeMatch(of: /[a-f0-9]{64}/) != nil else { throw ConnectionError.invalidReply }
            args += ["--accept-command", hash]
        }
        let text = try await run(args, pluginResult: true)
        guard let last = text.split(separator: "\n").last,
              let reply = try? JSONDecoder().decode(JSONValue.self, from: Data(last.utf8)) else {
            throw ConnectionError.invalidReply
        }
        return try Self.pluginResult(reply, key: plugin.key)
    }

    static func pluginResult(_ reply: JSONValue, key: String) throws -> PluginCommand? {
        if let shown = reply["shownCommand"], shown["pluginId"]?.string == key,
           let command = shown["command"]?.string, let hash = shown["sha256"]?.string {
            return PluginCommand(command: command, sha256: hash)
        }
        guard reply["outcome"] == "ok" else { throw ConnectionError.rejected }
        return nil
    }

    private func run(_ arguments: [String], input: Data = Data(), timeout: Duration = .seconds(90),
                     pluginResult: Bool = false) async throws -> String {
        var output = ""
        let status = try await process(arguments, timeout: timeout) { child in
            try child.stdin.write(contentsOf: input)
            try child.stdin.close()
        } line: { _, line in
            output += line + "\n"
        }
        // A command awaiting approval exits nonzero, with the challenge in the last JSON line.
        guard status == 0 || pluginResult else { throw ConnectionError.rejected }
        return output
    }

    private func control(_ id: String, name: String? = nil, enabled: Bool? = nil,
                         login: AsyncThrowingStream<URL, Error>.Continuation? = nil) async throws -> JSONValue {
        let args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--permission-prompt-tool", "stdio", "--no-session-persistence", "--model", "haiku"]
        let request = try ClaudeControl.encode(ClaudeControl.connectionRequest(id, server: name, enabled: enabled)) + [10]
        var result: JSONValue?
        var wait = ClaudeServerListWait()
        _ = try await process(args, timeout: .seconds(login == nil ? 30 : 300)) { child in
            try child.stdin.write(contentsOf: ClaudeControl.encode(ClaudeInitialization.initialize) + [10])
        } line: { child, line in
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else { return }
            if message["response"]?["request_id"] == "parabolic-initialize" {
                try? child.stdin.write(contentsOf: request)
                return
            }
            do {
                guard let body = try ClaudeControl.connectionReply(message, to: id) else { return }
                if id == "mcp_status", !wait.isOver(body, at: .now) {
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        try? child.stdin.write(contentsOf: request)
                    }
                    return
                }
                if let login {
                    login.yield(try Connection.authorizationURL(body["authUrl"]?.string))
                    login.finish()
                    return
                }
                result = body
            } catch {
                result = nil
            }
            child.signalGroup(SIGTERM)
        }
        guard let result else { throw ConnectionError.rejected }
        return result
    }

    private func process(_ arguments: [String], timeout: Duration,
                         start: (ChildProcess) throws -> Void,
                         line: (ChildProcess, String) -> Void) async throws -> Int32 {
        guard let executable else { throw ConnectionError.cliNotFound }
        try Task.checkCancellation()
        let child = try ChildProcess.spawn(executable: executable, arguments: arguments,
                                           environment: environment, directory: project)
        ledger.record(child.pid)
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            child.signalGroup(SIGKILL)
        }
        defer {
            watchdog.cancel()
            child.signalGroup(SIGKILL)
            ledger.forget(child.pid)
        }
        do { try start(child) } catch {
            child.signalGroup(SIGKILL)
            _ = await child.waitForExit()
            throw ConnectionError.rejected
        }
        let exit = await withTaskCancellationHandler {
            await child.readUntilExit { line(child, $0) }
        } onCancel: {
            child.signalGroup(SIGKILL)
        }
        try Task.checkCancellation()
        return exit.status
    }
}
