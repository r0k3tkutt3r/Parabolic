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
    /// Codex takes model, effort and mode per turn, so each turn/start carries the agent's current
    /// ones and a switch needs no restart.
    private var model = ""
    private var effort: String?
    private var approvals: Approvals { Approvals(mode) }
    private var mode = PermissionMode.default
    /// A review or compaction was asked for and its turn hasn't started. Only turn/started names the
    /// turn to interrupt, so a stop that comes sooner waits for it.
    private var isTurnPending = false
    private var compaction: Compacting?
    /// Notes that couldn't be put in the history, for the next turn to start with.
    private var unsavedNotes: String?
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
            case .default, .acceptEdits, .plan: (policy, reviewer) = ("untrusted", "user")
            case .auto: (policy, reviewer) = ("on-request", "auto_review")
            }
        }
    }

    /// Plan mode is Codex's collaboration mode, not an approval policy. Its settings name the model,
    /// so the thread's own stands in when the agent has none.
    private var collaborationMode: JSONValue {
        ["mode": mode == .plan ? "plan" : "default",
         "settings": ["model": .string(model), "reasoning_effort": effort.map(JSONValue.string) ?? .null,
                      "developer_instructions": .null]]
    }

    /// A compaction asked for. `turn` is nil until it starts.
    private struct Compacting {
        let notes: String?
        var turn: String?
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
        model = config.model
        effort = config.effort
        mode = config.permissionMode
        let (inbox, sink) = AsyncStream<CodexAppServer.Signal>.makeStream()
        Task { for await signal in inbox { await self.receive(signal) } }
        let instructions = await instructions(for: config)
        let opened: ThreadResult
        do {
            opened = try await openThread(config, instructions: instructions, attaching: sink)
        } catch {
            sink.finish()
            throw error
        }
        thread = opened.thread.id
        if self.model.isEmpty { self.model = opened.model ?? "" }
        // The store treats a resume as confirmed only on this event.
        continuation.yield(.sessionStarted(SessionRef(id: opened.thread.id), model: opened.model ?? config.model))
        return SessionRef(id: opened.thread.id)
    }

    /// A thread's own instructions replace the `developer_instructions` of the user's Codex config, so
    /// the bridge's come after those.
    private func instructions(for config: AgentConfig) async -> String? {
        guard let bridge = config.bridge?.instructions else { return nil }
        let read = try? await server.request("config/read", ConfigReadParams(cwd: config.folder.path), as: ConfigReadResult.self)
        return [read?.config.developerInstructions, bridge].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Opens the conversation the config names. When Codex no longer has it, asking again would fail
    /// every send, so a new one starts in its place.
    private func openThread(_ config: AgentConfig, instructions: String?,
                            attaching sink: CodexAppServer.Inbox) async throws -> ThreadResult {
        let cwd = config.folder.path
        let model = config.model.isEmpty ? nil : config.model
        let overrides = config.bridge.map(Self.overrides)
        do {
            if let branch = config.branch {
                return try await server.request(
                    "thread/fork",
                    ThreadForkParams(threadId: branch.from.id, lastTurnId: branch.upTo, cwd: cwd,
                                     approvalPolicy: approvals.policy, approvalsReviewer: approvals.reviewer,
                                     sandbox: Self.sandbox, config: overrides, developerInstructions: instructions),
                    as: ThreadResult.self, attaching: sink)
            }
            if let resume = config.resume {
                return try await server.request(
                    "thread/resume",
                    ThreadResumeParams(threadId: resume.id, cwd: cwd, model: model,
                                       approvalPolicy: approvals.policy, approvalsReviewer: approvals.reviewer,
                                       sandbox: Self.sandbox, config: overrides, developerInstructions: instructions),
                    as: ThreadResult.self, attaching: sink)
            }
        } catch let error as CodexAppServer.Failure where error.isMissingThread {
            continuation.yield(.notice("Codex no longer has this agent's earlier conversation, so it started a new one without that history."))
        }
        return try await server.request(
            "thread/start",
            ThreadStartParams(cwd: cwd, model: model, approvalPolicy: approvals.policy,
                              approvalsReviewer: approvals.reviewer, sandbox: Self.sandbox,
                              config: overrides, developerInstructions: instructions),
            as: ThreadResult.self, attaching: sink)
    }

    /// Adds the bridge to the MCP servers the user has configured: the dotted key merges with them,
    /// where an `mcp_servers` object would replace them.
    static func overrides(_ bridge: BridgeAccess) -> JSONValue {
        let asking = bridge.tools.filter(\.needsApproval).map { ($0.rawValue, ["approval_mode": "prompt"] as JSONValue) }
        return ["mcp_servers.\(BridgeTool.server)": [
            "command": .string(bridge.shim), "env": .object(bridge.environment.mapValues(JSONValue.string)),
            "tool_timeout_sec": .number(BridgeAccess.patience / .seconds(1)),
            "default_tools_approval_mode": "approve", "tools": .object(Dictionary(uniqueKeysWithValues: asking)),
        ]]
    }

    func send(_ input: UserInput) async throws {
        guard let thread else { throw Failure.notStarted }
        let items = Self.items(input)
        if let turn {
            do {
                _ = try await server.request("turn/steer", TurnSteerParams(threadId: thread, expectedTurnId: turn, input: items),
                                             as: TurnSteerResult.self)
                return
            } catch CodexAppServer.Failure.rejected {
                // The turn ended before the steer landed; the message starts the next one.
            }
        }
        let notes = unsavedNotes.map { [InputItem.text($0)] } ?? []
        let params = TurnStartParams(threadId: thread, input: notes + items, model: model.isEmpty ? nil : model, effort: effort,
                                     approvalPolicy: approvals.policy, approvalsReviewer: approvals.reviewer,
                                     collaborationMode: model.isEmpty ? nil : collaborationMode)
        let started = try await server.request("turn/start", params, as: TurnStartResult.self)
        turn = started.turn.id
        unsavedNotes = nil
    }

    func addToTurn(_ text: String) async throws -> Bool {
        guard let thread, let turn else { return false }
        do {
            _ = try await server.request("turn/steer", TurnSteerParams(threadId: thread, expectedTurnId: turn, input: [.text(text)]),
                                         as: TurnSteerResult.self)
            return true
        } catch CodexAppServer.Failure.rejected {
            return false
        }
    }

    /// A subagent calls from a thread of its own.
    func isOwnCall(_ origin: BridgeCallOrigin) async -> Bool { thread != nil && origin.threadID == thread }

    /// Images go before the text, as Codex's own app sends them; other files are named after it.
    static func items(_ input: UserInput) -> [InputItem] {
        let images = input.attachments.filter(\.isImage)
        let files = input.attachments.filter { !$0.isImage }.map(\.url.path)
        let text = ([input.text] + files).filter { !$0.isEmpty }.joined(separator: "\n")
        return images.map { InputItem.localImage($0.url) } + [.text(text)]
    }

    func interrupt() async throws {
        guard let thread else { return }
        if let turn {
            _ = try await server.request("turn/interrupt", TurnParams(threadId: thread, turnId: turn), as: Empty.self)
            return
        }
        if isTurnPending {
            interruptsPendingTurn = true
            return
        }
        var failure: (any Error)?
        for (child, turn) in parser.subagentThreads {
            guard let turn else { continue }
            do {
                _ = try await server.request("turn/interrupt", TurnParams(threadId: child, turnId: turn), as: Empty.self)
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
    }

    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        guard let pending = parser.answer(approval) else { return }
        switch pending.form {
        case .question:
            try await server.respond(to: pending.request, UserInputResponse(answers: [:]))
        case .command, .fileChange:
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

    func answer(_ question: ApprovalID, _ answers: QuestionAnswers?) async throws {
        guard let pending = parser.answer(question) else { return }
        let reply = (answers ?? [:]).mapValues(UserInputResponse.Answer.init(answers:))
        try await server.respond(to: pending.request, UserInputResponse(answers: reply))
    }

    /// Codex proposes its plan as the turn ends, so nothing is waiting on the decision.
    func respond(toPlan id: String, _ decision: PlanDecision) async throws {}

    func perform(_ action: HarnessAction) async throws {
        guard let thread else { throw Failure.notStarted }
        switch action {
        case .compact(let notes):
            compaction = Compacting(notes: notes)
            do {
                try await startPendingTurn { try await $0.request("thread/compact/start", ThreadParams(threadId: thread), as: Empty.self) }
            } catch {
                compaction = nil
                throw error
            }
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
        case .setModel(let model):
            self.model = model
        case .setEffort(let effort):
            self.effort = effort
        case .rename(let name):
            _ = try await server.request("thread/name/set", ThreadNameParams(threadId: thread, name: name), as: Empty.self)
        }
    }

    /// The answer is the whole server's, so it arrives on the server's own stream.
    func refreshLimits() async { await server.refreshLimits() }

    private func startPendingTurn(_ request: (CodexAppServer) async throws -> Empty) async throws {
        isTurnPending = true
        do { _ = try await request(server) } catch {
            isTurnPending = false
            throw error
        }
    }

    private func turnStarted(_ id: String) async {
        turn = id
        if isTurnPending { compaction?.turn = id }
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
            // Codex lets subagents work on when their agent's turn is interrupted.
            for (thread, turn) in [(thread, turn)] + parser.subagentThreads {
                if let turn { await server.post("turn/interrupt", TurnParams(threadId: thread, turnId: turn)) }
                await server.post("thread/unsubscribe", ThreadParams(threadId: thread))
                await server.detach(thread)
            }
        }
        thread = nil
        continuation.finish()
    }

    private func receive(_ signal: CodexAppServer.Signal) async {
        switch signal {
        case .lines(let lines):
            // Make the buffered child turns interruptible before publishing their arrival.
            var events: [AgentEvent] = []
            for line in lines { events += await receive(line) }
            for event in events { continuation.yield(event) }
        case .exited(let reason):
            thread = nil
            turn = nil
            isTurnPending = false
            continuation.yield(.turnFailed(reason))
            continuation.yield(.status(.error))
            continuation.finish()
        }
    }

    private func receive(_ line: CodexLine) async -> [AgentEvent] {
        if let id = line.elicitation(for: allowedTools) {
            try? await server.respond(to: id, Self.accepted)
            return []
        }
        let before = parser.activeTurnID
        let events = parser.parse(line)
        if case .request(let id, let method) = line.kind, !parser.isPending(id) {
            await server.reject(id, "Parabolic can't answer \(method) yet.")
        }
        switch (before, parser.activeTurnID) {
        case (_, let started?): if turn != started { await turnStarted(started) }
        case (let ended?, nil):
            if turn == ended { turn = nil }
            if let compaction, compaction.turn == ended {
                self.compaction = nil
                return [.compactionEnded(await finish(compaction, events))] + events
            }
        default: break
        }
        return events
    }

    /// Codex takes no instructions for a compaction, so the notes join the compacted history, before
    /// anyone hears that the turn is over and starts the next. As a user message they would stay through
    /// every later compaction.
    private func finish(_ compaction: Compacting, _ events: [AgentEvent]) async -> CompactionResult {
        for event in events {
            switch event {
            case .turnFailed(let reason): return .failed(reason)
            case .limitReached(let reason, let reset): return .limitReached(reason, resetsAt: reset)
            case .turnCompleted(let turn) where turn.interrupted: return .failed("The compaction was stopped.")
            default: break
            }
        }
        guard let notes = compaction.notes.map(SmartCompact.historyNotes), let thread else { return .done }
        let item = InjectItemsParams.Item(role: "developer", content: [.init(text: notes)])
        do {
            _ = try await server.request("thread/inject_items", InjectItemsParams(threadId: thread, items: [item]), as: Empty.self)
        } catch {
            unsavedNotes = notes
        }
        return .done
    }
}
