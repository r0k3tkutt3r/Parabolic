import Foundation

public struct CodexConnectionManager: ConnectionManager {
    public let harness = HarnessKind.codex
    public let scopes: [Connection.Scope] = [.user]
    public let serverChangesApplyLive = true
    private let project: URL
    private let server: CodexAppServer

    public init(project: URL) {
        self.init(project: project, server: AgentStore.codexServer)
    }

    init(project: URL, server: CodexAppServer) {
        self.project = project
        self.server = server
    }

    private func configuration() async throws -> MCPConfiguration {
        let params: JSONValue = ["cwd": .string(project.path), "includeLayers": .bool(true)]
        return try await server.connectionRequest("config/read", params, as: MCPConfiguration.self)
    }

    public func list() async throws -> [Connection] {
        let config = try await configuration()
        let needsProject = config.servers.keys.contains { config.scope(of: $0) == .project }
        let rows = try await server.mcpStatus(project: project, needsProject: needsProject)
        return Self.servers(config, rows)
    }

    static func servers(_ config: MCPConfiguration, _ rows: [JSONValue]) -> [Connection] {
        var inventory: [String: JSONValue] = [:]
        for row in rows {
            if let name = row["name"]?.string { inventory[name] = row }
        }
        // Codex's own link to the account's ChatGPT apps. Nobody configured it, and `codex mcp list` leaves it out.
        if inventory["codex_apps"]?["pluginId"]?.string == nil { inventory["codex_apps"] = nil }
        let names = Set(config.servers.keys).union(inventory.keys)
        let connections = names.sorted().map { name -> Connection in
            let status = inventory[name] ?? [:]
            let definition = config.servers[name] ?? ["url": status["httpUrl"] ?? .null]
            let scope = status["pluginId"]?.string.map(Connection.Scope.plugin) ?? config.scope(of: name)
            let state: Connection.Status
            if definition["enabled"] == .bool(false) {
                state = .off
            } else if let raw = status["runtimeStatus"]?.string {
                state = .init(raw)
            } else if status["authStatus"] == "notLoggedIn" {
                state = .needsSignIn
            } else if status["toolsError"]?.string != nil {
                state = .failed("MCP startup or tool discovery failed")
            } else if status["serverInfo"]?.fields != nil || status["tools"]?.keys.isEmpty == false {
                state = .connected
            } else if status["pluginId"]?.string != nil {
                // `config/read` leaves out a plugin's servers. One that Codex started has server info or an error.
                state = .off
            } else {
                state = .unknown("unknown")
            }
            let secrets = ["env", "http_headers", "env_http_headers"].flatMap { definition[$0]?.keys ?? [] }
            return Connection(harness: .codex, name: name, scope: scope,
                              transport: .init(config: definition, fallback: "unknown"), status: state,
                              tools: status["tools"]?.fields == nil ? nil : status["tools"]?.keys,
                              secretNames: secrets.sorted())
        }
        return Connection.includingBridge(connections, harness: .codex)
    }

    public func add(_ draft: ServerDraft) async throws {
        guard scopes.contains(draft.scope) else { throw ConnectionError.unsupported }
        let value = try draft.configuration(for: harness)
        guard try await configuration().servers[draft.name] == nil else { throw ConnectionError.alreadyExists }
        try await write("mcp_servers.\(Self.key(draft.name))", value)
    }

    public func remove(_ connection: Connection) async throws {
        try require(.remove, for: connection)
        try await write("mcp_servers.\(Self.key(connection.name))", .null)
    }

    public func setEnabled(_ enabled: Bool, for connection: Connection) async throws {
        try require(.toggle, for: connection)
        try await write("mcp_servers.\(Self.key(connection.name)).enabled", .bool(enabled))
    }

    public func reconnect(_ connection: Connection) async throws {
        try require(.reconnect, for: connection)
        try await reload()
    }

    public func signIn(_ connection: Connection) async throws -> URL {
        try require(.signIn, for: connection)
        let result = try await call("mcpServer/oauth/login", ["name": .string(connection.name)])
        return try Connection.authorizationURL(result["authorizationUrl"]?.string)
    }

    /// A single quoted TOML component, even for a plugin id containing dots.
    private static func key(_ name: String) -> String { JSONValue.string(name).compactText }

    private func write(_ path: String, _ value: JSONValue) async throws {
        let params = ConfigValueWrite(keyPath: path, value: value)
        let reply = try await server.connectionRequest("config/value/write", params, as: JSONValue.self)
        guard reply["status"] == "ok" else { throw ConnectionError.rejected }
        try await reload()
    }

    private func reload() async throws {
        _ = try await call("config/mcpServer/reload", .null)
    }

    private func call(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        try await server.connectionRequest(method, params, as: JSONValue.self)
    }

    public func plugins() async throws -> [ConnectionPlugin] {
        let params: JSONValue = ["cwds": .array([.string(project.path)])]
        async let available = call("plugin/list", params)
        async let installed = call("plugin/installed", params)
        return try await Self.plugins([available, installed])
    }

    static func plugins(_ catalogs: [JSONValue]) throws -> [ConnectionPlugin] {
        var result: [String: ConnectionPlugin] = [:]
        for catalog in catalogs {
            guard let markets = catalog["marketplaces"]?.array else { throw ConnectionError.invalidReply }
            for market in markets {
                guard let marketplace = market["name"]?.string else { continue }
                for item in market["plugins"]?.array ?? [] {
                    guard let key = item["id"]?.string, let name = item["name"]?.string else { continue }
                    let installed = item["installed"] == .bool(true)
                    result[key] = ConnectionPlugin(
                        harness: .codex, name: name, marketplace: marketplace,
                        version: item["localVersion"]?.string ?? item["version"]?.string, scope: .user,
                        installed: installed, enabled: item["enabled"] == .bool(true),
                        source: item["source"]?["path"]?.string ?? item["source"]?["url"]?.string,
                        canInstall: !installed && item["availability"] == "AVAILABLE" && item["installPolicy"] != "NOT_AVAILABLE",
                        key: key, marketplacePath: market["path"]?.string)
                }
            }
        }
        return result.values.sorted { $0.key < $1.key }
    }

    private func location(_ plugin: ConnectionPlugin) throws -> JSONValue {
        guard plugin.harness == harness else { throw ConnectionError.unsupported }
        if let path = plugin.marketplacePath {
            return ["pluginName": .string(plugin.name), "marketplacePath": .string(path)]
        }
        return ["pluginName": .string(plugin.name), "remoteMarketplaceName": .string(plugin.marketplace)]
    }

    public func contents(of plugin: ConnectionPlugin) async throws -> PluginContents? {
        try Self.contents(await call("plugin/read", location(plugin)))
    }

    static func contents(_ reply: JSONValue) throws -> PluginContents {
        guard let plugin = reply["plugin"] else { throw ConnectionError.invalidReply }
        return PluginContents(commands: plugin["skills"]?.array?.compactMap { $0["name"]?.string } ?? [],
                              agents: [], hooks: plugin["hooks"]?.array?.compactMap { $0["eventName"]?.string } ?? [],
                              servers: plugin["mcpServers"]?.array?.compactMap(\.string) ?? [])
    }

    public func install(_ plugin: ConnectionPlugin, accepting hash: String?) async throws -> PluginCommand? {
        guard plugin.canInstall, hash == nil else { throw ConnectionError.unsupported }
        _ = try await call("plugin/install", location(plugin))
        try await reload()
        return nil
    }

    public func setEnabled(_ enabled: Bool, for plugin: ConnectionPlugin) async throws {
        guard plugin.harness == harness, plugin.canManage else { throw ConnectionError.unsupported }
        try await write("plugins.\(Self.key(plugin.key)).enabled", .bool(enabled))
    }

    public func uninstall(_ plugin: ConnectionPlugin) async throws {
        guard plugin.harness == harness, plugin.canManage else { throw ConnectionError.unsupported }
        _ = try await call("plugin/uninstall", ["pluginId": .string(plugin.key)])
        try await reload()
    }
}
