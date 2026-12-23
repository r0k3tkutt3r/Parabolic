import Foundation
import Testing
@testable import ParabolicKit

/// Keeps servers in memory and records what it was asked to do.
private final class FakeManager: ConnectionManager, @unchecked Sendable {
    let harness: HarnessKind
    let scopes: [Connection.Scope]
    let serverChangesApplyLive: Bool
    var rows: [Connection] = []
    var installed: [ConnectionPlugin] = []
    var log: [String] = []
    var failing: ConnectionError?
    var refusesCommands = false
    /// Limits `failing` to the calls that start with this.
    var failingOnly = ""

    init(_ harness: HarnessKind, scopes: [Connection.Scope], live: Bool = false) {
        self.harness = harness
        self.scopes = scopes
        serverChangesApplyLive = live
    }

    private func act(_ entry: String) throws {
        log.append(entry)
        if let failing, entry.hasPrefix(failingOnly) { throw failing }
    }

    func list() async throws -> [Connection] { rows }
    func add(_ draft: ServerDraft) async throws { try act("add \(draft.name) \(draft.scope.label)") }
    func remove(_ server: Connection) async throws {
        try act("remove \(server.name)")
        rows.removeAll { $0.id == server.id }
    }
    func setEnabled(_ enabled: Bool, for server: Connection) async throws { try act("enabled \(enabled)") }
    func reconnect(_ server: Connection) async throws { try act("reconnect") }
    func signIn(_ server: Connection) async throws -> URL { URL(string: "https://example.com")! }
    func plugins() async throws -> [ConnectionPlugin] { installed }
    func contents(of plugin: ConnectionPlugin) async throws -> PluginContents? { nil }
    func install(_ plugin: ConnectionPlugin, accepting hash: String?) async throws -> PluginCommand? {
        try act("install \(hash ?? "unaccepted")")
        return hash == nil || refusesCommands ? PluginCommand(command: "make", sha256: "abc") : nil
    }
    func setEnabled(_ enabled: Bool, for plugin: ConnectionPlugin) async throws { try act("plugin \(enabled)") }
    func uninstall(_ plugin: ConnectionPlugin) async throws { try act("uninstall") }
}

private func plugin(_ name: String, installed: Bool) -> ConnectionPlugin {
    ConnectionPlugin(harness: .claude, name: name, marketplace: "market", version: nil, scope: .user,
                     installed: installed, enabled: installed, source: nil, canInstall: !installed,
                     key: "\(name)@market", marketplacePath: nil)
}

@MainActor @Suite struct ConnectionsModelTests {
    private let claude = FakeManager(.claude, scopes: [.local, .project, .user])
    private let codex = FakeManager(.codex, scopes: [.user], live: true)
    private var model: ConnectionsModel { ConnectionsModel(managers: [claude, codex]) }

    private func form() -> ServerForm {
        var form = ServerForm()
        form.name = "sample"
        form.commandLine = "python3 server.py"
        form.scope = .local
        return form
    }

    @Test func aHarnessWithoutTheChosenScopeUsesItsOwnAndSaysSo() async {
        let model = model
        #expect(model.scopeNotes(for: form()) == ["Codex adds it at user scope."])
        #expect(await model.add(form()) == [.claude, .codex])
        #expect(claude.log == ["add sample Local"])
        #expect(codex.log == ["add sample User"])
    }

    @Test func aHarnessThatRefusesLeavesTheOtherAdded() async {
        codex.failing = .alreadyExists
        let model = model
        #expect(await model.add(form()) == [.claude])
        #expect(model.problem == "Codex already has a server of that name.")
    }

    @Test func aRefusedAddBlamesTheNameOnlyWhenAServerHasIt() async {
        claude.failing = .rejected
        var form = form()
        form.harnesses = [.claude]
        let model = model
        #expect(await model.add(form).isEmpty)
        #expect(model.problem == "Claude Code refused the request.")

        func server(_ scope: Connection.Scope) -> Connection {
            Connection(harness: .claude, name: "sample", scope: scope, transport: .other("x"),
                       status: .connected, tools: nil, secretNames: [])
        }
        // The same name at another scope is no conflict.
        claude.rows = [server(.user)]
        #expect(await model.add(form).isEmpty)
        #expect(model.problem == "Claude Code refused the request.")
        claude.rows = [server(.local)]
        #expect(await model.add(form).isEmpty)
        #expect(model.problem == "Claude Code already has a server of that name.")
    }

    @Test func onlyHarnessesThatCantApplyAChangeSayItWaits() {
        #expect(model.serverNote(.claude) == "Applies to new conversations")
        #expect(model.serverNote(.codex) == nil)
        #expect(model.pluginNote(.codex) == "Applies to new conversations")
    }

    @Test func replacingRemovesOnlyOnceTheNewDefinitionIsSound() async {
        let old = Connection(harness: .claude, name: "sample", scope: .user, transport: .stdio(command: "old"),
                             status: .connected, tools: nil, secretNames: ["TOKEN"])
        var form = ServerForm(replacing: old, secretNames: old.secretNames)
        #expect(form.harnesses == [.claude] && form.commandLine.isEmpty && form.secrets.map(\.name) == ["TOKEN"])
        form.commandLine = "new 'unclosed"
        claude.rows = [old]
        let model = model
        await model.loadServers()
        #expect(await model.add(form, replacing: old).isEmpty)
        #expect(claude.log.isEmpty)
        form.commandLine = "new"
        #expect(await model.add(form, replacing: old) == [.claude])
        #expect(claude.log == ["remove sample", "add sample User"])
    }

    @Test func aReplaceThatLosesTheOldServerSaysSoUntilARetryAddsTheNewOne() async {
        let old = Connection(harness: .claude, name: "sample", scope: .user, transport: .stdio(command: "old"),
                             status: .connected, tools: nil, secretNames: ["TOKEN"])
        var form = ServerForm(replacing: old, secretNames: old.secretNames)
        form.commandLine = "new"
        claude.rows = [old]
        let model = model
        await model.loadServers()
        let gone = "The old server sample was already removed. Choose Replace again to add the new one."
        claude.failing = .rejected

        claude.failingOnly = "remove"
        #expect(await model.add(form, replacing: old).isEmpty)
        #expect(model.problem?.contains(gone) == false && claude.rows == [old])

        claude.failingOnly = "add"
        for _ in 1...2 {
            #expect(await model.add(form, replacing: old).isEmpty)
            #expect(model.problem?.hasSuffix(gone) == true)
        }

        claude.failing = nil
        #expect(await model.add(form, replacing: old) == [.claude])
        #expect(model.problem == nil)
        #expect(claude.log == ["remove sample", "remove sample", "add sample User", "add sample User", "add sample User"])
    }

    @Test func anInstallThatWantsACommandRunIsReturnedForApproval() async throws {
        let model = model
        let command = try #require(await model.install(plugin("tool", installed: false)))
        #expect(command.command == "make")
        #expect(await model.install(plugin("tool", installed: false), accepting: command.sha256) == nil)
        #expect(claude.log == ["install unaccepted", "install abc"])
    }

    @Test func anInstallRefusedAfterItsCommandWasAcceptedSaysSo() async throws {
        claude.refusesCommands = true
        let model = model
        let command = try #require(await model.install(plugin("tool", installed: false)))
        #expect(model.problem == nil)
        #expect(await model.install(plugin("tool", installed: false), accepting: command.sha256) == nil)
        #expect(model.problem == "Claude Code refused the install, although you accepted its command.")
    }

    @Test func pluginsOnOfferShowOnlyWhenSearchedAndNeverRepeatAnInstalledOne() async {
        claude.installed = [plugin("lint", installed: true), plugin("lint", installed: false),
                            plugin("linear", installed: false), plugin("lima", installed: false)]
        let model = model
        await model.loadPlugins()
        #expect(model.shownPlugins(.claude, matching: "").available.isEmpty)
        #expect(model.shownPlugins(.claude, matching: "").installed.map(\.name) == ["lint"])
        let found = model.shownPlugins(.claude, matching: "li", limit: 1)
        #expect(found.installed.map(\.name) == ["lint"])
        #expect(found.available.map(\.name) == ["linear"] && found.more == 1)
    }

    @Test(arguments: [
        ("python3  /tmp/a.py --x", ["python3", "/tmp/a.py", "--x"]),
        (#"run "two words" 'it''s' a\ b"#, ["run", "two words", "its", "a b"]),
        (#"run "" "say \"hi\"" 'C:\new'"#, ["run", "", #"say "hi""#, #"C:\new"#]),
        ("   ", []),
    ]) func aCommandLineSplitsAsAShellWouldSplitIt(line: String, words: [String]) throws {
        #expect(try ServerForm.words(line) == words)
    }

    @Test func aLeadingTildeIsExpandedAndAnUnclosedQuoteIsRefused() throws {
        #expect(try ServerForm.words("~/bin/x a~b") == [NSHomeDirectory() + "/bin/x", "a~b"])
        #expect(throws: ConnectionError.invalidTransport) { try ServerForm.words("run 'x") }
    }

    @Test func secretsBecomeEnvironmentForACommandAndHeadersForAnAddress() throws {
        var form = form()
        form.secrets = [.init(name: "TOKEN", value: "s3cret"), .init()]
        let command = try form.draft(scope: .user).configuration(for: .claude)
        #expect(command["env"] == ["TOKEN": "s3cret"])
        #expect(form.secretNameTitle == "Variable name")
        form.kind = .address
        #expect(form.secretNameTitle == "Header name")
        form.address = "https://example.com/mcp"
        let address = try form.draft(scope: .user).configuration(for: .codex)
        #expect(address["http_headers"] == ["TOKEN": "s3cret"])
    }

    @Test func aProjectServersRemovalSaysTheFileIsShared() {
        let server = Connection(harness: .claude, name: "a", scope: .project, transport: .other("x"),
                                status: .off, tools: nil, secretNames: [])
        #expect(server.removalWarning.contains("team may share"))
        #expect(server.argumentsNote == nil)
    }

    @Test func aCommandsRowSaysItsArgumentsAreLeftOut() throws {
        let config: JSONValue = ["command": "npx", "args": .array(["--token", "s3cret"])]
        let server = Connection(harness: .claude, name: "a", scope: .user, transport: .init(config: config, fallback: "x"),
                                status: .connected, tools: nil, secretNames: [])
        #expect(server.argumentsNote == "Its arguments aren't shown, because they can hold secrets.")
        #expect(!String(reflecting: server).contains("s3cret"))
    }
}
