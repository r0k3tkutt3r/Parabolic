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
        if let branch = config.branch {
            args += ["--resume", branch.from.id, "--fork-session"]
            if let point = branch.upTo { args += ["--resume-session-at", point] }
        } else if let resume = config.resume {
            args += ["--resume", resume.id]
        }
        if let effort = config.effort { args += ["--effort", effort] }
        // Fast mode is a setting, not a flag; the CLI reports in system/init whether it took.
        if config.fastMode { args += ["--settings", #"{"fastMode":true}"#] }
        if let bridge = config.bridge {
            let server: JSONValue = ["command": .string(bridge.shim),
                                     "env": .object(bridge.environment.mapValues(JSONValue.string)),
                                     "timeout": .number(BridgeAccess.patience / .milliseconds(1))]
            args += ["--mcp-config", JSONValue.object(["mcpServers": [BridgeTool.server: server]]).compactText,
                     "--allowedTools", allowedTools(for: bridge).joined(separator: ","),
                     "--append-system-prompt", bridge.instructions]
        }
        return args
    }

    /// The last rule lets it look at its browser's screenshots, which are outside its folder. A rule's
    /// absolute path starts with two slashes.
    private static func allowedTools(for bridge: BridgeAccess) -> [String] {
        bridge.tools.filter { !$0.needsApproval }.map(\.qualifiedName)
            + ["Read(/\(BrowserAction.screenshots(of: bridge.agent).path)/**)"]
    }

    public func start(_ config: AgentConfig) async throws -> SessionRef? {
        guard child == nil, !stopping else { return config.resume }
        guard let executable = LoginEnvironment.which("claude") else { throw Failure.cliNotFound }
        let child = try ChildProcess.spawn(executable: executable, arguments: Self.arguments(for: config),
                                           environment: Self.environment, directory: config.folder)
        ledger.record(child.pid)
        self.child = child
        Task.detached { [continuation] in
            var parser = ClaudeEventParser()
            let exit = await child.readUntilExit { line in
                let decoded = ClaudeLine(json: line)
                if let decoded {
                    for message in self.control.withLock({ $0.receive(decoded) }) { Task { try? await self.write(message) } }
                }
                for event in parser.parse(decoded, raw: line) { continuation.yield(event) }
            }
            await self.exited(child, exit)
        }
        // Claude reports its session id with the first turn, not at launch.
        return config.resume
    }

    /// Some models get the task tools, which keep the checklist, only when asked for.
    static let environment = LoginEnvironment.variables.merging(["CLAUDE_CODE_ENABLE_TODO_TOOLS": "1"]) { $1 }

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
        try write(["type": "user", "message": ["role": "user", "content": Self.content(input)]])
    }

    public func addToTurn(_ text: String) async throws -> Bool {
        // After the turn's last response the CLI would start another turn on it.
        guard control.withLock({ $0.willCallModelAgain }) else { return false }
        try await send(UserInput(text: text))
        return true
    }

    /// The CLI's line for the call comes over another pipe than the call itself, by a few milliseconds
    /// first or last. For a subagent's own subagent it never comes.
    public func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool {
        guard let id = origin.toolUseID else { return false }
        let deadline = ContinuousClock.now + Self.lineWait
        while !Task.isCancelled {
            if let isOwn = control.withLock({ $0.marks[id] }) { return isOwn }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    static let lineWait = Duration.seconds(2)

    /// Images the model can see come first, as the CLI's own app sends them; any other file, or an
    /// image too big to send, is named for the CLI to read.
    static func content(_ input: UserInput) -> JSONValue {
        var images: [JSONValue] = [], mentions: [String] = []
        for attachment in input.attachments {
            if attachment.isImage, let type = Attachment.imageTypes[attachment.url.pathExtension.lowercased()],
               let data = try? Data(contentsOf: attachment.url), data.count <= maxImageBytes {
                images.append(["type": "image", "source": ["type": "base64", "media_type": .string(type),
                                                           "data": .string(data.base64EncodedString())]])
            } else {
                let path = attachment.url.path
                mentions.append(path.contains(" ") ? "@\"\(path)\"" : "@\(path)")
            }
        }
        let text = ([input.text] + (mentions.isEmpty ? [] : [mentions.joined(separator: " ")]))
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return images.isEmpty ? .string(text) : .array(images + [["type": "text", "text": .string(text)]])
    }

    static let maxImageBytes = 5 * 1024 * 1024

    public func interrupt() async throws {
        try control("int-", ["subtype": "interrupt"])
    }

    private func control(_ prefix: String, _ request: JSONValue) throws {
        requestCount += 1
        try write(ClaudeControl.request(id: prefix + String(requestCount), request))
    }

    /// A no-op for a request the CLI has withdrawn or that was already answered.
    public func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        guard let reply = control.withLock({ $0.answer(approval, decision) }) else { return }
        try write(reply)
    }

    public func answer(_ question: ApprovalID, _ answers: QuestionAnswers?) async throws {
        guard let reply = control.withLock({ $0.answer(question: question, answers) }) else { return }
        try write(reply)
    }

    public func respond(toPlan id: String, _ decision: PlanDecision) async throws {
        guard let reply = control.withLock({ $0.respond(toPlan: id, decision) }) else { return }
        try write(reply)
    }

    public func perform(_ action: HarnessAction) async throws {
        switch action {
        case .compact(let notes):
            try await send(UserInput(text: notes.map { "/compact \(SmartCompact.summaryInstructions($0))" } ?? "/compact"))
        case .review(let instructions):
            try await send(UserInput(text: instructions.map { "/review \($0)" } ?? "/review"))
        default:
            guard let (prefix, request) = Self.controlRequest(for: action) else { return }
            try control(prefix, request)
        }
    }

    public func refreshLimits() async { try? write(control.withLock { $0.usageRequest() }) }

    /// The control request that does an action mid-session, and its id's prefix; nil for an action
    /// that is a message instead.
    static func controlRequest(for action: HarnessAction) -> (String, JSONValue)? {
        switch action {
        case .compact, .review: nil
        case .setPermissionMode(let mode):
            (ClaudeControl.modeRequestPrefix, ["subtype": "set_permission_mode", "mode": .string(mode.rawValue)])
        case .setModel(let model):
            ("model-", ["subtype": "set_model", "model": .string(model)])
        case .setEffort(let effort):
            ("effort-", ["subtype": "apply_flag_settings", "settings": ["effortLevel": effort.map(JSONValue.string) ?? .null]])
        case .rename(let title):
            ("rename-", ["subtype": "rename_session", "title": .string(title), "source": "host"])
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
