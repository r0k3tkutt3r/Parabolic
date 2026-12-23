import Foundation
import Observation

/// The two lists of the Connections page.
public enum ConnectionsTab: String, CaseIterable, Sendable {
    case servers, plugins
    public var title: String { rawValue.capitalized }
}

/// What the Connections page shows for one project folder, read and changed only through the managers.
@MainActor @Observable
public final class ConnectionsModel {
    public struct Listing<Item: Sendable>: Sendable {
        public var items: [Item] = []
        public var isLoading = false
        public var hasLoaded = false
        public var problem: String?

        public init(items: [Item] = [], hasLoaded: Bool = false) {
            self.items = items
            self.hasLoaded = hasLoaded
        }
    }

    public private(set) var servers: [HarnessKind: Listing<Connection>] = [:]
    public private(set) var plugins: [HarnessKind: Listing<ConnectionPlugin>] = [:]
    /// Harnesses with a change in flight. Two writes to one configuration could lose one of them.
    public private(set) var busy: Set<HarnessKind> = []
    /// Names only, by server id, read when a row is opened.
    public private(set) var secretNames: [String: [String]] = [:]
    /// Why the last change didn't happen.
    public var problem: String?

    @ObservationIgnored private let managers: [any ConnectionManager]
    /// Servers a replace removed and hasn't added back, by id.
    @ObservationIgnored private var removedByReplace: [String: Connection.Scope] = [:]

    public init(managers: [any ConnectionManager]) {
        self.managers = managers
    }

    public convenience init(project: URL) {
        self.init(managers: [ClaudeConnectionManager(project: project), CodexConnectionManager(project: project)])
    }

    public var harnesses: [HarnessKind] { managers.map(\.harness) }

    public func serverNote(_ harness: HarnessKind) -> String? {
        manager(harness)?.serverChangesApplyLive == false ? "Applies to new conversations" : nil
    }

    public func pluginNote(_ harness: HarnessKind) -> String? {
        manager(harness)?.pluginChangesApplyLive == false ? "Applies to new conversations" : nil
    }

    // MARK: - Reading

    public func loadServers() async {
        await withTaskGroup(of: Void.self) { group in
            for harness in harnesses { group.addTask { await self.reloadServers(harness) } }
        }
    }

    public func loadPlugins() async {
        await withTaskGroup(of: Void.self) { group in
            for harness in harnesses { group.addTask { await self.reloadPlugins(harness) } }
        }
    }

    private func reloadServers(_ harness: HarnessKind) async {
        guard let manager = manager(harness) else { return }
        servers[harness, default: .init()].isLoading = true
        do {
            let items = try await manager.list()
            servers[harness] = .init(items: items, hasLoaded: true)
            // Back again, by whatever means.
            for item in items where removedByReplace[item.id] == item.scope { removedByReplace[item.id] = nil }
            secretNames = secretNames.filter { id, _ in !id.hasPrefix("\(harness.rawValue):") }
        } catch {
            servers[harness]?.isLoading = false
            servers[harness]?.hasLoaded = true
            servers[harness]?.problem = Self.words(error, harness)
        }
    }

    private func reloadPlugins(_ harness: HarnessKind) async {
        guard let manager = manager(harness) else { return }
        plugins[harness, default: .init()].isLoading = true
        do {
            plugins[harness] = .init(items: try await manager.plugins(), hasLoaded: true)
        } catch {
            plugins[harness]?.isLoading = false
            plugins[harness]?.hasLoaded = true
            plugins[harness]?.problem = Self.words(error, harness)
        }
    }

    public func loadSecretNames(_ server: Connection) async {
        guard let manager = manager(server.harness) else { return }
        secretNames[server.id] = (try? await manager.secretNames(for: server)) ?? server.secretNames
    }

    /// Installed plugins always show; the ones on offer only once something is typed, a screenful at most.
    public func shownPlugins(_ harness: HarnessKind, matching query: String, limit: Int = 30)
        -> (installed: [ConnectionPlugin], available: [ConnectionPlugin], more: Int) {
        let query = query.trimmingCharacters(in: .whitespaces)
        let all = plugins[harness]?.items ?? []
        let matching = query.isEmpty ? all : all.filter {
            $0.name.localizedStandardContains(query) || $0.marketplace.localizedStandardContains(query)
        }
        let installed = matching.filter(\.installed)
        // Claude's catalog repeats what's installed.
        let taken = Set(all.filter(\.installed).map(\.key))
        let available = query.isEmpty ? [] : matching.filter { !$0.installed && !taken.contains($0.key) }
        return (installed, Array(available.prefix(limit)), max(0, available.count - limit))
    }

    // MARK: - Changing

    public func setEnabled(_ enabled: Bool, for server: Connection) async {
        await change(server.harness, reload: reloadServers) { try await $0.setEnabled(enabled, for: server) }
    }

    public func reconnect(_ server: Connection) async {
        await change(server.harness, reload: reloadServers) { try await $0.reconnect(server) }
    }

    public func remove(_ server: Connection) async {
        await change(server.harness, reload: reloadServers) { try await $0.remove(server) }
    }

    /// The address to open in the browser, or nil when the CLI gave none.
    public func signIn(_ server: Connection) async -> URL? {
        var url: URL?
        await change(server.harness, reload: nil) { url = try await $0.signIn(server) }
        return url
    }

    /// Adds to each chosen harness and returns those that took it, so a retry doesn't add one twice.
    /// With `replacing`, the old server goes first, because neither CLI can change one in place.
    public func add(_ form: ServerForm, replacing old: Connection? = nil) async -> Set<HarnessKind> {
        problem = nil
        var added: Set<HarnessKind> = []
        var failures: [String] = []
        for manager in managers where form.harnesses.contains(manager.harness) {
            let harness = manager.harness
            guard busy.insert(harness).inserted else { continue }
            defer { busy.remove(harness) }
            var refusal: (any Error)?
            do {
                let draft = try form.draft(scope: form.scope(in: manager.scopes))
                // Nothing is removed for a definition that can't be added.
                _ = try draft.configuration(for: harness)
                // A retry doesn't remove what the first try already did.
                if let old, old.harness == harness, removedByReplace[old.id] == nil {
                    try await manager.remove(old)
                    removedByReplace[old.id] = old.scope
                }
                try await manager.add(draft)
                added.insert(harness)
                if let old { removedByReplace[old.id] = nil }
            } catch {
                refusal = error
            }
            await reloadServers(harness)
            if var refusal {
                // Claude gives no reason, so the list has to say whether the name was taken.
                if old == nil, refusal as? ConnectionError == .rejected, holds(form.name, form.scope(in: manager.scopes), harness) {
                    refusal = ConnectionError.alreadyExists
                }
                var failure = Self.words(refusal, harness)
                if let old, old.harness == harness, removedByReplace[old.id] != nil {
                    failure += " The old server \(old.name) was already removed. Choose Replace again to add the new one."
                }
                failures.append(failure)
            }
        }
        if !failures.isEmpty { problem = failures.joined(separator: "\n") }
        return added
    }

    private func holds(_ name: String, _ scope: Connection.Scope, _ harness: HarnessKind) -> Bool {
        servers[harness]?.items.contains { $0.name == name && $0.scope == scope } == true
    }

    /// Where each chosen harness that can't use the picked scope will put the server instead.
    public func scopeNotes(for form: ServerForm) -> [String] {
        managers.filter { form.harnesses.contains($0.harness) }.compactMap { manager in
            let used = form.scope(in: manager.scopes)
            return used == form.scope ? nil : "\(manager.harness.displayName) adds it at \(used.label.lowercased()) scope."
        }
    }

    public func scopes(for harnesses: Set<HarnessKind>) -> [Connection.Scope] {
        var result: [Connection.Scope] = []
        for manager in managers where harnesses.contains(manager.harness) {
            result += manager.scopes.filter { !result.contains($0) }
        }
        return result
    }

    public func contents(of plugin: ConnectionPlugin) async -> PluginContents? {
        problem = nil
        do { return try await manager(plugin.harness)?.contents(of: plugin) }
        catch {
            problem = Self.words(error, plugin.harness)
            return nil
        }
    }

    /// Returns the command a marketplace wants run first, to be shown and accepted before trying again.
    public func install(_ plugin: ConnectionPlugin, accepting hash: String? = nil) async -> PluginCommand? {
        var command: PluginCommand?
        await change(plugin.harness, reload: reloadPlugins) {
            let next = try await $0.install(plugin, accepting: hash)
            if let hash, next?.sha256 == hash { throw ConnectionError.commandRefused }
            command = next
        }
        return command
    }

    public func setEnabled(_ enabled: Bool, for plugin: ConnectionPlugin) async {
        await change(plugin.harness, reload: reloadPlugins) { try await $0.setEnabled(enabled, for: plugin) }
    }

    public func uninstall(_ plugin: ConnectionPlugin) async {
        await change(plugin.harness, reload: reloadPlugins) { try await $0.uninstall(plugin) }
    }

    /// Lists again even after a failure, so the page shows what the CLI now holds.
    private func change(_ harness: HarnessKind, reload: ((HarnessKind) async -> Void)?,
                        _ operation: (any ConnectionManager) async throws -> Void) async {
        guard let manager = manager(harness), busy.insert(harness).inserted else { return }
        defer { busy.remove(harness) }
        problem = nil
        do { try await operation(manager) } catch { problem = Self.words(error, harness) }
        await reload?(harness)
    }

    private func manager(_ harness: HarnessKind) -> (any ConnectionManager)? {
        managers.first { $0.harness == harness }
    }

    /// The managers drop the CLI's own text, which can echo a submitted value.
    static func words(_ error: any Error, _ harness: HarnessKind) -> String {
        let name = harness == .claude ? "Claude Code" : harness.displayName
        return switch error as? ConnectionError {
        case .invalidName: "A server name takes letters, digits, - and _, and can't be \(BridgeTool.server)."
        case .invalidTransport: "Enter a command, or a web address starting with http or https."
        case .alreadyExists: "\(name) already has a server of that name."
        case .unsupported: "\(name) can't do that here."
        case .rejected: "\(name) refused the request."
        case .invalidReply: "\(name) replied in a way Parabolic doesn't understand. Updating it may help."
        case .commandRefused: "\(name) refused the install, although you accepted its command."
        case .cliNotFound: "Couldn't find the \(name) CLI on your login shell's PATH."
        case nil: "\(name) couldn't be asked."
        }
    }
}

/// What the Add Server sheet holds. Secret values live only here, until the CLI takes them on stdin.
public struct ServerForm: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case command, address
        public var title: String { self == .command ? "Command" : "Web address" }
    }

    public struct Secret: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public var name: String
        public var value: String
        public init(name: String = "", value: String = "") {
            self.name = name
            self.value = value
        }
    }

    public var harnesses: Set<HarnessKind>
    public var name = ""
    public var kind = Kind.command
    public var commandLine = ""
    public var address = ""
    /// Environment variables for a command, headers for a web address.
    public var secrets: [Secret] = []
    public var scope = Connection.Scope.user

    public init(harnesses: Set<HarnessKind> = Set(HarnessKind.allCases)) {
        self.harnesses = harnesses
    }

    /// The form for giving a server new values. The CLIs don't report its arguments, its values or
    /// an address's query, so all of those are typed again.
    public init(replacing server: Connection, secretNames: [String]) {
        self.init(harnesses: [server.harness])
        name = server.name
        scope = server.scope
        if case .http = server.transport { kind = .address }
        secrets = secretNames.map { Secret(name: $0) }
    }

    public var secretsTitle: String { kind == .command ? "Environment" : "Headers" }

    public var secretNameTitle: String { kind == .command ? "Variable name" : "Header name" }

    public var isComplete: Bool {
        !harnesses.isEmpty && !name.isEmpty
            && !(kind == .command ? commandLine : address).trimmingCharacters(in: .whitespaces).isEmpty
    }

    func scope(in supported: [Connection.Scope]) -> Connection.Scope {
        supported.contains(scope) ? scope : supported.first ?? scope
    }

    func draft(scope: Connection.Scope) throws -> ServerDraft {
        let values = Dictionary(secrets.filter { !$0.name.isEmpty }.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        switch kind {
        case .command:
            let words = try Self.words(commandLine)
            guard let command = words.first else { throw ConnectionError.invalidTransport }
            return ServerDraft(name: name, scope: scope, transport: .stdio(
                command: command, arguments: Array(words.dropFirst()), environment: values))
        case .address:
            guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)) else {
                throw ConnectionError.invalidTransport
            }
            return ServerDraft(name: name, scope: scope, transport: .http(url, headers: values))
        }
    }

    /// Splits a command line as a shell would, without expanding anything but a leading `~`.
    static func words(_ line: String) throws -> [String] {
        var words: [String] = []
        var word: String?
        var quote: Character?
        var characters = line.makeIterator()
        while let character = characters.next() {
            if character == quote {
                quote = nil
            } else if character == "\\", quote != "'" {
                guard let next = characters.next() else { throw ConnectionError.invalidTransport }
                if quote == "\"", next != "\"", next != "\\" { word = (word ?? "") + "\\" }
                word = (word ?? "") + String(next)
            } else if quote != nil {
                word?.append(character)
            } else if character == "\"" || character == "'" {
                quote = character
                word = word ?? ""
            } else if character.isWhitespace {
                if let word { words.append(word) }
                word = nil
            } else if character == "~", word == nil {
                word = "~"
            } else {
                word = (word ?? "") + String(character)
            }
        }
        guard quote == nil else { throw ConnectionError.invalidTransport }
        if let word { words.append(word) }
        return words.map { $0 == "~" || $0.hasPrefix("~/") ? NSString(string: $0).expandingTildeInPath : $0 }
    }
}

extension Connection.Scope {
    public var label: String {
        switch self {
        case .user: "User"
        case .project: "Project"
        case .local: "Local"
        case .plugin(let name): "Plugin \(name)"
        case .account: "claude.ai account"
        case .builtIn: "Built in"
        case .unknown(let raw): raw
        }
    }
}

extension Connection.Status {
    public var label: String {
        switch self {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .needsSignIn: "Needs sign-in"
        case .failed: "Failed"
        case .off: "Off"
        case .unknown(let raw): raw
        }
    }

    public var symbol: String {
        switch self {
        case .connected: "checkmark.circle.fill"
        case .connecting: "ellipsis.circle"
        case .needsSignIn: "person.badge.key.fill"
        case .failed: "xmark.octagon.fill"
        case .off: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }

    public var tint: ColorToken {
        switch self {
        case .connected: .statusFinished
        case .connecting: .statusWorking
        case .needsSignIn: .approvalTint
        case .failed: .errorTint
        case .off, .unknown: .statusIdle
        }
    }
}

extension Connection {
    /// Where a server that no CLI command can change is managed.
    public var managementURL: URL? {
        scope == .account ? URL(string: "https://claude.ai/settings/connectors") : nil
    }

    /// What an opened row leaves out.
    public var argumentsNote: String? {
        guard case .stdio = transport, scope != .builtIn else { return nil }
        return "Its arguments aren't shown, because they can hold secrets."
    }

    public var removalWarning: String {
        let base = "\(name) is removed from \(harness.displayName)'s \(scope.label.lowercased()) scope."
        return scope == .project ? "\(base) That file is in the project, so your team may share it." : base
    }
}
