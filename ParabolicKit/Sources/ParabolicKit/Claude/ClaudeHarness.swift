import Darwin
import Foundation
import Synchronization

/// One long-lived `claude -p` process speaking stream-json on stdio.
public actor ClaudeHarness: Harness {
    public nonisolated let kind = HarnessKind.claude
    public nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let ledger: ProcessLedger
    private var child: ChildProcess?
    private var stopping = false
    private var requestCount = 0
    /// Shared with the stdout reader, which records each prompt before its event reaches the app.
    private nonisolated let control = Mutex(ClaudeControl())

    public enum Failure: Error, CustomStringConvertible {
        case cliNotFound
        case notRunning

        public var description: String {
            switch self {
            case .cliNotFound: "Couldn't find the `claude` CLI on your login shell's PATH."
            case .notRunning: "Claude isn't running."
            }
        }
    }

    init(ledger: ProcessLedger) {
        self.ledger = ledger
        (events, continuation) = AsyncStream.makeStream()
    }

    public init(pidsFile: URL) {
        self.init(ledger: ProcessLedger(file: pidsFile))
    }

    static func arguments(for config: AgentConfig) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages",
                    "--model", config.model,
                    "--permission-prompt-tool", "stdio",
                    // Always said, so the user's own CLI default can't differ from what the app shows.
                    "--permission-mode", config.permissionMode.rawValue]
        if let resume = config.resume { args += ["--resume", resume.id] }
        if let effort = config.effort { args += ["--effort", effort] }
        // Fast mode is a setting, not a flag; the CLI reports in system/init whether it took.
        if config.fastMode { args += ["--settings", #"{"fastMode":true}"#] }
        if let bridge = config.bridge {
            let server: JSONValue = ["command": .string(bridge.shim),
                                     "env": .object(bridge.environment.mapValues(JSONValue.string))]
            args += ["--mcp-config", JSONValue.object(["mcpServers": [BridgeTool.server: server]]).compactText,
                     "--allowedTools", allowedTools(for: bridge).joined(separator: ","),
                     "--append-system-prompt", bridge.instructions]
        }
        return args
    }

    /// The last rule lets it look at its browser's screenshots, which are outside its folder. A rule's
    /// absolute path starts with two slashes.
    private static func allowedTools(for bridge: BridgeAccess) -> [String] {
        BridgeTool.allCases.filter { !$0.needsApproval }.map(\.qualifiedName)
            + ["Read(/\(BrowserAction.screenshots(of: bridge.agent).path)/**)"]
    }

    public func start(_ config: AgentConfig) async throws -> SessionRef? {
        guard child == nil, !stopping else { return config.resume }
        guard let executable = LoginEnvironment.which("claude") else { throw Failure.cliNotFound }
        let child = try ChildProcess.spawn(executable: executable, arguments: Self.arguments(for: config),
                                           environment: LoginEnvironment.variables, directory: config.folder)
        ledger.record(child.pid)
        self.child = child
        Task.detached { [continuation] in
            var parser = ClaudeEventParser()
            let exit = await child.readUntilExit { line in
                let decoded = ClaudeLine(json: line)
                if let decoded, let reply = self.control.withLock({ $0.receive(decoded) }) {
                    Task { try? await self.write(reply) }
                }
                for event in parser.parse(decoded, raw: line) { continuation.yield(event) }
            }
            await self.exited(child, exit)
        }
        // Claude reports its session id with the first turn, not at launch.
        return config.resume
    }

    private func exited(_ exitedChild: ChildProcess, _ exit: ChildProcess.Exit) {
        // Tool subprocesses outlive the CLI in its group; with the CLI gone nothing would stop them.
        exitedChild.signalGroup(SIGKILL)
        ledger.forget(exitedChild.pid)
        if !stopping {
            let detail = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            continuation.yield(.turnFailed("Claude exited (\(Self.describe(exit.status)))" + (detail.isEmpty ? "" : ":\n\(detail)")))
            continuation.yield(.status(.error))
        }
        child = nil
        continuation.finish()
    }

    private static func describe(_ status: Int32) -> String {
        let signal = status & 0x7f
        return signal == 0 ? "status \((status >> 8) & 0xff)" : "signal \(signal)"
    }

    public func send(_ input: UserInput) async throws {
        try write(["type": "user", "message": ["role": "user", "content": .string(input.text)]])
    }

    public func interrupt() async throws {
        try control("int-", ["subtype": "interrupt"])
    }

    private func control(_ prefix: String, _ request: JSONValue) throws {
        requestCount += 1
        try write(["type": "control_request", "request_id": .string(prefix + String(requestCount)), "request": request])
    }

    /// A no-op for a request the CLI has withdrawn or that was already answered.
    public func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        guard let reply = control.withLock({ $0.answer(approval, decision) }) else { return }
        try write(reply)
    }

    public func perform(_ action: HarnessAction) async throws {
        switch action {
        case .compact: try await send(UserInput(text: "/compact"))
        case .review(let instructions):
            try await send(UserInput(text: instructions.map { "/review \($0)" } ?? "/review"))
        case .setPermissionMode(let mode):
            try control(ClaudeControl.modeRequestPrefix, ["subtype": "set_permission_mode", "mode": .string(mode.rawValue)])
        }
    }

    /// Closes stdin and signals the group; escalates to SIGKILL if it outlives a grace period.
    public func stop() async {
        stopping = true
        guard let child else {
            continuation.finish()
            return
        }
        try? child.stdin.close()
        child.signalGroup(SIGTERM)
        for _ in 0..<40 where self.child != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if self.child != nil { child.signalGroup(SIGKILL) }
    }

    private func write(_ message: JSONValue) throws {
        guard let child, !stopping else { throw Failure.notRunning }
        var line = try ClaudeControl.encode(message)
        line.append(0x0A)
        try child.stdin.write(contentsOf: line)
    }
}
