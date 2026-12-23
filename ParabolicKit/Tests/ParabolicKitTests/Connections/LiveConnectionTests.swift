import Foundation
import Testing
@testable import ParabolicKit

/// PARABOLIC_LIVE=1 swift test --filter LiveConnectionTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARABOLIC_LIVE"] == "1"), .serialized)
struct LiveConnectionTests {
    @Test(.timeLimit(.minutes(3)), arguments: HarnessKind.allCases)
    func connections(_ harness: HarnessKind) async throws {
        let home = Fixture.claudeDir.appending(path: "../../ParabolicKit/.build/\(UUID())").standardized
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appending(path: "project")
        let codex = home.appending(path: ".codex")
        for folder in [project, codex] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // With a temporary HOME, invoking macOS security can open a Keychain Not Found dialog.
        let bin = home.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let stub = bin.appending(path: "security")
        try "#!/bin/sh\nexit 1\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        try #require(FileManager.default.isExecutableFile(atPath: stub.path))
        let environment = [
            "HOME": home.path, "CODEX_HOME": codex.path, "CLAUDE_CONFIG_DIR": home.appending(path: ".claude").path,
            "PATH": bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1", "BROWSER": "/usr/bin/false"
        ]
        let executable = try #require(LoginEnvironment.which(harness.rawValue))
        let cli = CLI(harness: harness, executable: executable, project: project, environment: environment)
        try cli.addMarketplace(home.appending(path: "example"))

        let ledger = ProcessLedger(file: home.appending(path: "pids"))
        defer { ledger.terminateAll() }
        let server = CodexAppServer(ledger: ledger) {
            try ChildProcess.spawn(executable: executable, arguments: ["app-server"], environment: environment, directory: project)
        }
        let manager: any ConnectionManager = switch harness {
        case .claude: ClaudeConnectionManager(project: project, executable: executable, environment: environment)
        case .codex: CodexConnectionManager(project: project, server: server)
        }
        try await checkServers(manager, cli)
        try await checkPlugins(manager, cli)
        ledger.terminateAll()
        for _ in 0..<100 {
            if await server.pid == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await server.pid == nil)
    }

    private func checkServers(_ manager: any ConnectionManager, _ cli: CLI) async throws {
        let secret = UUID().uuidString
        let script = Fixture.claudeDir.deletingLastPathComponent().appending(path: "mcp-server.py")
        let draft = ServerDraft(name: "sample", scope: cli.harness == .claude ? .local : .user,
                                transport: .stdio(command: "/usr/bin/python3", arguments: [script.path],
                                                  environment: ["FAKE_SECRET": secret]))
        let monitor = Task.detached { try await cli.observeAdd(secret: secret) }
        defer { monitor.cancel() }
        try await manager.add(draft)
        monitor.cancel()
        try await monitor.value

        func verify(enabled: Bool) async throws -> Connection {
            let rows = try await manager.list()
            let row = try #require(rows.first { $0.name == "sample" })
            let leaksSecret = String(reflecting: row).contains(secret)
            #expect(!leaksSecret)
            #expect(row.status == (enabled ? .connected : .off))
            if enabled { #expect(row.toolCount == 2) }
            #expect(try cli.serverEnabled() == enabled)
            return row
        }
        let added = try await verify(enabled: true)
        #expect(try await manager.secretNames(for: added) == ["FAKE_SECRET"])
        try await manager.setEnabled(false, for: added)
        let disabled = try await verify(enabled: false)
        try await manager.setEnabled(true, for: disabled)
        let enabled = try await verify(enabled: true)
        try await manager.reconnect(enabled)
        let reconnected = try await verify(enabled: true)
        try await manager.remove(reconnected)
        #expect(try await manager.list().allSatisfy { $0.name != "sample" })
        #expect(try cli.serverEnabled() == nil)
    }

    private func checkPlugins(_ manager: any ConnectionManager, _ cli: CLI) async throws {
        func verify(enabled: Bool?) async throws -> ConnectionPlugin {
            let plugins = try await manager.plugins()
            let plugin = try #require(plugins.first { $0.name == "demo" })
            #expect(plugin.installed == (enabled != nil))
            if let enabled { #expect(plugin.enabled == enabled) }
            #expect(try cli.pluginEnabled() == enabled)
            return plugin
        }
        let available = try await verify(enabled: nil)
        let prompt = try await manager.install(available, accepting: nil)
        if cli.harness == .claude {
            let command = try #require(prompt)
            try #require(command.command == CLI.installCommand)
            #expect(try cli.pluginEnabled() == nil)
            let retry = try await manager.install(available, accepting: command.sha256)
            #expect(retry == nil)
        } else {
            #expect(prompt == nil)
        }
        let installed = try await verify(enabled: true)
        try await manager.setEnabled(false, for: installed)
        let disabled = try await verify(enabled: false)
        try await manager.setEnabled(true, for: disabled)
        let enabled = try await verify(enabled: true)
        try await manager.uninstall(enabled)
        _ = try await verify(enabled: nil)
    }
}

private struct CLI: Sendable {
    let harness: HarnessKind
    let executable: String
    let project: URL
    let environment: [String: String]

    static let installCommand = #"echo "$HOME/example/demo""#

    func addMarketplace(_ folder: URL) throws {
        func write(_ path: String, _ content: String) throws {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        switch harness {
        case .claude:
            let marketplace: JSONValue = [
                "name": "example", "owner": ["name": "Tester"],
                "plugins": .array([["name": "demo", "version": "1.0.0", "description": "Example",
                                    "source": ["source": "command", "command": .string(Self.installCommand)]]])
            ]
            try write(".claude-plugin/marketplace.json", marketplace.compactText)
            try write("demo/.claude-plugin/plugin.json", #"{"name":"demo","description":"Example","version":"1.0.0"}"#)
            try write("demo/commands/hello.md", "Say hello")
        case .codex:
            try write(".agents/plugins/marketplace.json", """
                {"name":"example","interface":{"displayName":"Example"},"plugins":[
                  {"name":"demo","source":{"source":"local","path":"./plugins/demo"},"category":"Productivity",
                   "policy":{"installation":"AVAILABLE","authentication":"ON_INSTALL"}}]}
                """)
            try write("plugins/demo/.codex-plugin/plugin.json", """
                {"name":"demo","description":"Example","version":"1.0.0","skills":"./skills/"}
                """)
            try write("plugins/demo/skills/hello/SKILL.md", "---\nname: hello\ndescription: Example\n---\nSay hello")
        }
        _ = try run(["plugin", "marketplace", "add", folder.path, "--json"])
    }

    func serverEnabled() throws -> Bool? {
        switch harness {
        case .claude:
            let output = try run(["mcp", "list"])
            guard let row = output.split(separator: "\n").first(where: { $0.hasPrefix("sample:") }) else { return nil }
            try #require(row.contains("Connected") || row.contains("Disabled"))
            return row.contains("Connected")
        case .codex:
            let rows = try JSONDecoder().decode([JSONValue].self, from: Data(run(["mcp", "list", "--json"]).utf8))
            return rows.first { $0["name"] == "sample" }.map { $0["enabled"] == .bool(true) }
        }
    }

    func pluginEnabled() throws -> Bool? {
        let output = try run(["plugin", "list", "--json"])
        let list = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
        let rows = try #require(harness == .claude ? list.array : list["installed"]?.array)
        let idKey = harness == .claude ? "id" : "pluginId"
        return rows.first { $0[idKey] == "demo@example" }.map { $0["enabled"] == .bool(true) }
    }

    func observeAdd(secret: String) async throws {
        let parent = try #require(ProcessTree.entry(for: ProcessInfo.processInfo.processIdentifier))
        var observed = false
        repeat {
            let pids = ProcessTree.running(under: [parent]).map { String($0.pid) }
            let output = try run(["-ww", "-o", "command=", "-p", pids.joined(separator: ",")], program: "/bin/ps")
            let leaked = output.contains(secret)
            try #require(!leaked)
            if output.contains(harness == .claude ? "mcp add-json sample" : "codex app-server") { observed = true }
            try? await Task.sleep(for: .milliseconds(10))
        } while !Task.isCancelled
        #expect(observed, "ps saw the CLI during add")
    }

    private func run(_ arguments: [String], program: String? = nil) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: program ?? executable)
        process.arguments = arguments
        process.currentDirectoryURL = project
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "Failed to run \(arguments)")
        return String(decoding: bytes, as: UTF8.self)
    }
}
