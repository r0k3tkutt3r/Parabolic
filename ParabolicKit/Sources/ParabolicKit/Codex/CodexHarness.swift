import Foundation

/// One Codex agent: a thread on the shared app-server.
actor CodexHarness: Harness {
    nonisolated let kind = HarnessKind.codex
    nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let server: CodexAppServer
    private var parser = CodexEventParser()
    private var thread: String?
    /// The running turn, known from the turn/start answer before its turn/started arrives.
    private var turn: String?
    /// Codex takes effort per turn, so each turn/start carries the one the agent was started with.
    private var effort: String?
    /// Sent with each turn/start, so a switch needs no restart.
    private var approvals: Approvals { Approvals(mode) }
    private var mode = PermissionMode.default
    /// A review or compaction was asked for and its turn hasn't started. Only turn/started names the
    /// turn to interrupt, so a stop that comes sooner waits for it.
    private var isTurnPending = false
    private var interruptsPendingTurn = false
    private var stopped = false
    /// MCP tools the user allowed for the session. Codex has no such answer for them, so it asks every time.
    private var allowedTools: Set<String> = []

    /// `untrusted` is what makes Codex ask before a command that writes, even inside the
    /// workspace-write sandbox; `on-request` ran `touch x.txt` without asking. Its auto mode needs
    /// `on-request`: under `untrusted`, Codex ignores `auto_review` and still asks the user.
    struct Approvals {
        let policy: String
        let reviewer: String

        init(_ mode: PermissionMode) {
            switch mode {
            case .default: (policy, reviewer) = ("untrusted", "user")
            case .auto: (policy, reviewer) = ("on-request", "auto_review")
            }
        }
    }

    static let sandbox = "workspace-write"

    enum Failure: Error, CustomStringConvertible {
        case notStarted

        var description: String { "The Codex thread isn't open." }
    }

    init(server: CodexAppServer) {
        self.server = server
        (events, continuation) = AsyncStream.makeStream()
    }

    func start(_ config: AgentConfig) async throws -> SessionRef? {
        if let thread { return SessionRef(id: thread) }
        guard !stopped else { return config.resume }
        parser = CodexEventParser(folder: config.folder.path)
        effort = config.effort
        mode = config.permissionMode
        let (inbox, sink) = AsyncStream<CodexAppServer.Signal>.makeStream()
        Task { for await signal in inbox { await self.receive(signal) } }
        let cwd = config.folder.path
        let model = config.model.isEmpty ? nil : config.model
        let overrides = config.bridge.map(Self.overrides)
        let instructions = config.bridge?.instructions
        let opened: ThreadResult
        do {
            if let resume = config.resume {
                opened = try await server.request(
                    "thread/resume",
                    ThreadResumeParams(threadId: resume.id, cwd: cwd, model: model,
                                       approvalPolicy: approvals.policy, approvalsReviewer: approvals.reviewer,
                                       sandbox: Self.sandbox, config: overrides, developerInstructions: instructions),
                    as: ThreadResult.self, attaching: sink)
            } else {
                opened = try await server.request(
                    "thread/start",
                    ThreadStartParams(cwd: cwd, model: model, approvalPolicy: approvals.policy,
                                      approvalsReviewer: approvals.reviewer, sandbox: Self.sandbox,
                                      config: overrides, developerInstructions: instructions),
                    as: ThreadResult.self, attaching: sink)
            }
        } catch {
            sink.finish()
            throw error
        }
        thread = opened.thread.id
        // The store treats a resume as confirmed only on this event.
        continuation.yield(.sessionStarted(SessionRef(id: opened.thread.id), model: opened.model ?? config.model))
        return SessionRef(id: opened.thread.id)
    }

    /// Adds the bridge to the MCP servers the user has configured: the dotted key merges with them,
    /// where an `mcp_servers` object would replace them.
    static func overrides(_ bridge: BridgeAccess) -> JSONValue {
        let asking = BridgeTool.allCases.filter(\.needsApproval).map { ($0.rawValue, ["approval_mode": "prompt"] as JSONValue) }
        return ["mcp_servers.\(BridgeTool.server)": [
            "command": .string(bridge.shim), "env": .object(bridge.environment.mapValues(JSONValue.string)),
            "default_tools_approval_mode": "approve", "tools": .object(Dictionary(uniqueKeysWithValues: asking)),
        ]]
    }

    func send(_ input: UserInput) async throws {
        guard let thread else { throw Failure.notStarted }
        let text = [TextInput(text: input.text)]
        if let turn {
            do {
                _ = try await server.request("turn/steer", TurnSteerParams(threadId: thread, expectedTurnId: turn, input: text),
                                             as: TurnSteerResult.self)
                return
            } catch CodexAppServer.Failure.rejected {
                // The turn ended before the steer landed; the message starts the next one.
            }
        }
        let params = TurnStartParams(threadId: thread, input: text, effort: effort, approvalPolicy: approvals.policy,
                                     approvalsReviewer: approvals.reviewer)
        let started = try await server.request("turn/start", params, as: TurnStartResult.self)
        turn = started.turn.id
    }

    func interrupt() async throws {
        guard let thread else { return }
        guard let turn else {
            interruptsPendingTurn = isTurnPending
            return
        }
        _ = try await server.request("turn/interrupt", TurnParams(threadId: thread, turnId: turn), as: Empty.self)
    }

    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        guard let pending = parser.answer(approval) else { return }
        switch pending.form {
        case .decision:
            let answer = switch decision {
            case .allowOnce: "accept"
            case .allowForSession: "acceptForSession"
            case .deny: "decline"
            }
            try await server.respond(to: pending.request, ApprovalResponse(decision: answer))
        case .elicitation(let tool):
            if decision == .allowForSession { allowedTools.insert(tool) }
            let answer = decision == .deny ? ElicitationResponse(action: "decline") : Self.accepted
            try await server.respond(to: pending.request, answer)
        }
    }

    private static let accepted = ElicitationResponse(action: "accept", content: .object([:]))

    func perform(_ action: HarnessAction) async throws {
        guard let thread else { throw Failure.notStarted }
        switch action {
        case .compact:
            try await startPendingTurn { try await $0.request("thread/compact/start", ThreadParams(threadId: thread), as: Empty.self) }
        case .review(let instructions):
            let target = instructions.map { ReviewStartParams.Target(type: "custom", instructions: $0) }
                ?? ReviewStartParams.Target(type: "uncommittedChanges")
            if mode == .default {
                // review/start takes no approval policy, and a captured review ran `touch` unasked.
                continuation.yield(.notice("Codex runs a review's commands without asking, inside this project's sandbox."))
            }
            // The answer names a different turn than turn/started does, so its id is no use.
            try await startPendingTurn {
                try await $0.request("review/start", ReviewStartParams(threadId: thread, target: target), as: Empty.self)
            }
        case .setPermissionMode(let mode):
            self.mode = mode
        }
    }

    private func startPendingTurn(_ request: (CodexAppServer) async throws -> Empty) async throws {
        isTurnPending = true
        do { _ = try await request(server) } catch {
            isTurnPending = false
            throw error
        }
    }

    private func turnStarted(_ id: String) async {
        turn = id
        isTurnPending = false
        guard interruptsPendingTurn, let thread else { return }
        interruptsPendingTurn = false
        await server.post("turn/interrupt", TurnParams(threadId: thread, turnId: id))
    }

    /// Leaves the shared server running; a turn in flight is interrupted so it can't keep acting
    /// for an agent that's gone.
    func stop() async {
        stopped = true
        for _ in 0..<40 where isTurnPending { try? await Task.sleep(for: .milliseconds(50)) }
        if let thread {
            if let turn { await server.post("turn/interrupt", TurnParams(threadId: thread, turnId: turn)) }
            await server.post("thread/unsubscribe", ThreadParams(threadId: thread))
            await server.detach(thread)
        }
        thread = nil
        continuation.finish()
    }

    private func receive(_ signal: CodexAppServer.Signal) async {
        switch signal {
        case .line(let line):
            if let id = line.elicitation(for: allowedTools) {
                try? await server.respond(to: id, Self.accepted)
                return
            }
            let before = parser.activeTurnID
            for event in parser.parse(line) { continuation.yield(event) }
            if case .request(let id, let method) = line.kind, !parser.isPending(id) {
                await server.reject(id, "Parabolic can't answer \(method) yet.")
            }
            switch (before, parser.activeTurnID) {
            case (_, let started?): if turn != started { await turnStarted(started) }
            case (let ended?, nil) where turn == ended: turn = nil
            default: break
            }
        case .exited(let reason):
            thread = nil
            turn = nil
            isTurnPending = false
            continuation.yield(.turnFailed(reason))
            continuation.yield(.status(.error))
            continuation.finish()
        }
    }
}
