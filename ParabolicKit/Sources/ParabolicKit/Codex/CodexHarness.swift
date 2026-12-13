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
    private var stopped = false

    /// `untrusted` is what makes Codex ask before a command that writes, even inside the
    /// workspace-write sandbox; `on-request` ran `touch x.txt` without asking.
    static let approvalPolicy = "untrusted"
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
        let (inbox, sink) = AsyncStream<CodexAppServer.Signal>.makeStream()
        Task { for await signal in inbox { await self.receive(signal) } }
        let cwd = config.folder.path
        let model = config.model.isEmpty ? nil : config.model
        let opened: ThreadResult
        do {
            if let resume = config.resume {
                opened = try await server.request(
                    "thread/resume",
                    ThreadResumeParams(threadId: resume.id, cwd: cwd, model: model,
                                       approvalPolicy: Self.approvalPolicy, sandbox: Self.sandbox),
                    as: ThreadResult.self, attaching: sink)
            } else {
                opened = try await server.request(
                    "thread/start",
                    ThreadStartParams(cwd: cwd, model: model, approvalPolicy: Self.approvalPolicy, sandbox: Self.sandbox),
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
        let started = try await server.request("turn/start", TurnStartParams(threadId: thread, input: text, effort: effort),
                                               as: TurnStartResult.self)
        turn = started.turn.id
    }

    func interrupt() async throws {
        guard let thread, let turn else { return }
        _ = try await server.request("turn/interrupt", TurnParams(threadId: thread, turnId: turn), as: Empty.self)
    }

    func respond(to approval: ApprovalID, _ decision: ApprovalDecision) async throws {
        guard let id = parser.answer(approval) else { return }
        let answer = switch decision {
        case .allowOnce: "accept"
        case .allowForSession: "acceptForSession"
        case .deny: "decline"
        }
        try await server.respond(to: id, ApprovalResponse(decision: answer))
    }

    func perform(_ action: HarnessAction) async throws {
        guard let thread else { throw Failure.notStarted }
        switch action {
        case .compact: _ = try await server.request("thread/compact/start", ThreadParams(threadId: thread), as: Empty.self)
        }
    }

    /// Leaves the shared server running; a turn in flight is interrupted so it can't keep acting
    /// for an agent that's gone.
    func stop() async {
        stopped = true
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
            if case .request(let id, let method) = line.kind, !CodexEventParser.approvalMethods.contains(method) {
                await server.reject(id, "Parabolic can't answer \(method) yet.")
            }
            let before = parser.activeTurnID
            for event in parser.parse(line) { continuation.yield(event) }
            switch (before, parser.activeTurnID) {
            case (_, let started?): turn = started
            case (let ended?, nil) where turn == ended: turn = nil
            default: break
            }
        case .exited(let reason):
            thread = nil
            turn = nil
            continuation.yield(.turnFailed(reason))
            continuation.yield(.status(.error))
            continuation.finish()
        }
    }
}
