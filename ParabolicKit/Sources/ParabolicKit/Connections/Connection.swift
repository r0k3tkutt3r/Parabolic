import Foundation

/// A display snapshot. Only a draft, sent on stdin, holds environment or header values.
public struct Connection: Identifiable, Equatable, Sendable {
    public enum Scope: Hashable, Sendable {
        case user, project, local, plugin(String), account, builtIn, unknown(String)

        init(_ raw: String) {
            switch raw {
            case "user": self = .user
            case "project": self = .project
            case "local": self = .local
            case "claudeai": self = .account
            case "builtin": self = .builtIn
            default: self = .unknown(raw)
            }
        }

        var writableName: String? {
            switch self {
            case .user: "user"
            case .project: "project"
            case .local: "local"
            default: nil
            }
        }
    }

    public enum Transport: Equatable, Sendable {
        case stdio(command: String), http(URL), other(String)

        init(config: JSONValue, fallback: String) {
            if let command = config["command"]?.string {
                self = .stdio(command: command)
            } else if let raw = config["url"]?.string,
                      var parts = URLComponents(string: raw), ["http", "https"].contains(parts.scheme) {
                parts.user = nil
                parts.password = nil
                parts.query = nil
                parts.fragment = nil
                self = parts.url.map(Self.http) ?? .other(fallback)
            } else {
                self = .other(fallback)
            }
        }
    }

    public enum Status: Equatable, Sendable {
        case connected, connecting, needsSignIn, failed(String?), off, unknown(String)

        init(_ raw: String, failure: String? = nil) {
            switch raw {
            case "connected": self = .connected
            case "pending", "connecting", "starting", "notStarted": self = .connecting
            case "needs-auth", "authenticationRequired": self = .needsSignIn
            case "failed", "cancelled": self = .failed(failure)
            case "disabled", "off": self = .off
            default: self = .unknown(raw)
            }
        }
    }

    public enum Action: Sendable { case toggle, reconnect, remove, signIn }

    public var id: String { "\(harness.rawValue):\(name)" }
    public let harness: HarnessKind
    public let name: String
    public let scope: Scope
    public let transport: Transport
    public let status: Status
    public let tools: [String]?
    public var toolCount: Int? { tools?.count }
    public let secretNames: [String]

    /// Nil when the CLI didn't say, so no switch can show it.
    public var isOn: Bool? {
        switch status {
        case .unknown: nil
        case .off: false
        default: true
        }
    }

    public var actions: Set<Action> {
        guard name != BridgeTool.server, scope.writableName != nil,
              harness == .claude || scope == .user else { return [] }
        var result: Set<Action> = [.remove, .toggle]
        if status != .off { result.insert(.reconnect) }
        if status == .needsSignIn { result.insert(.signIn) }
        return result
    }

    static func includingBridge(_ rows: [Self], harness: HarnessKind) -> [Self] {
        let bridge = rows.first { $0.name == BridgeTool.server }
        let builtIn = Self(harness: harness, name: BridgeTool.server, scope: .builtIn,
                           transport: .stdio(command: "parabolic-mcp"), status: bridge?.status ?? .unknown("Built in"),
                           tools: bridge?.tools ?? BridgeTool.allCases.map(\.rawValue), secretNames: [])
        return rows.filter { $0.name != BridgeTool.server } + [builtIn]
    }
}

public struct ServerDraft: Sendable {
    public enum Transport: Sendable {
        case stdio(command: String, arguments: [String], environment: [String: String])
        case http(URL, headers: [String: String])
    }

    public let name: String
    public let scope: Connection.Scope
    public let transport: Transport

    public init(name: String, scope: Connection.Scope, transport: Transport) {
        self.name = name
        self.scope = scope
        self.transport = transport
    }

    func configuration(for harness: HarnessKind) throws -> JSONValue {
        guard name != BridgeTool.server, name.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9_-]*/) != nil else {
            throw ConnectionError.invalidName
        }
        var config: [String: JSONValue]
        switch transport {
        case let .stdio(command, arguments, environment):
            guard !command.isEmpty else { throw ConnectionError.invalidTransport }
            config = ["command": .string(command), "args": .array(arguments.map(JSONValue.string)),
                      "env": .object(environment.mapValues(JSONValue.string))]
            if harness == .claude { config["type"] = "stdio" }
        case let .http(url, headers):
            guard ["http", "https"].contains(url.scheme), url.host != nil, url.user == nil, url.password == nil else {
                throw ConnectionError.invalidTransport
            }
            config = ["url": .string(url.absoluteString)]
            config[harness == .claude ? "headers" : "http_headers"] = .object(headers.mapValues(JSONValue.string))
            if harness == .claude { config["type"] = "http" }
        }
        return .object(config)
    }
}

public struct ConnectionPlugin: Identifiable, Equatable, Sendable {
    public let harness: HarnessKind
    public let name: String
    public let marketplace: String
    public let version: String?
    public let scope: Connection.Scope
    public let installed: Bool
    public let enabled: Bool
    public let source: String?
    public let canInstall: Bool
    public var canManage: Bool { installed && scope.writableName != nil && marketplace != "builtin" }
    public var id: String { "\(harness.rawValue):\(key):\(scope)" }
    let key: String
    let marketplacePath: String?
}

public struct PluginContents: Equatable, Sendable {
    public let commands: [String]
    public let agents: [String]
    public let hooks: [String]
    public let servers: [String]
}

/// Show this exact command, then supply its hash only if the user confirms.
public struct PluginCommand: Equatable, Sendable {
    public let command: String
    public let sha256: String
}

public enum ConnectionError: Error, Equatable {
    case invalidName, invalidTransport, alreadyExists, unsupported, rejected, invalidReply, cliNotFound
    /// The CLI asked for the same command again after it was accepted.
    case commandRefused
}

/// Bound to the folder the user selected. Listing can start configured processes.
public protocol ConnectionManager: Sendable {
    var harness: HarnessKind { get }
    var scopes: [Connection.Scope] { get }
    var serverChangesApplyLive: Bool { get }
    var pluginChangesApplyLive: Bool { get }
    func list() async throws -> [Connection]
    func add(_ draft: ServerDraft) async throws
    func remove(_ server: Connection) async throws
    func setEnabled(_ enabled: Bool, for server: Connection) async throws
    func reconnect(_ server: Connection) async throws
    /// Open the returned URL only in response to an explicit sign-in request.
    func signIn(_ server: Connection) async throws -> URL
    func secretNames(for server: Connection) async throws -> [String]
    func plugins() async throws -> [ConnectionPlugin]
    func contents(of plugin: ConnectionPlugin) async throws -> PluginContents?
    func install(_ plugin: ConnectionPlugin, accepting hash: String?) async throws -> PluginCommand?
    func setEnabled(_ enabled: Bool, for plugin: ConnectionPlugin) async throws
    func uninstall(_ plugin: ConnectionPlugin) async throws
}

extension ConnectionManager {
    public var pluginChangesApplyLive: Bool { false }

    public func secretNames(for server: Connection) async throws -> [String] { server.secretNames }

    func require(_ action: Connection.Action, for server: Connection) throws {
        guard server.harness == harness, server.actions.contains(action) else { throw ConnectionError.unsupported }
    }
}

extension JSONValue {
    var fields: [String: JSONValue]? {
        if case .object(let values) = self { values } else { nil }
    }

    var keys: [String] { fields?.keys.sorted() ?? [] }
}

extension Connection {
    static func authorizationURL(_ raw: String?) throws -> URL {
        guard let raw, let url = URL(string: raw), url.host != nil,
              ["https", "http"].contains(url.scheme) else { throw ConnectionError.invalidReply }
        return url
    }
}
