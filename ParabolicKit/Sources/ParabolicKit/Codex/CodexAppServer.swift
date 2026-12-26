import Darwin
import Foundation

/// The one `codex app-server` every Codex agent shares, speaking JSON-RPC over stdio. Spawned on
/// first use; when it dies, each attached agent hears why, and the next use spawns a fresh one.
actor CodexAppServer {
    /// What an agent's inbox receives: the lines of its thread and its subagents' in order, then
    /// possibly the server's death.
    enum Signal: Sendable {
        case lines([CodexLine])
        case exited(String)
    }

    typealias Inbox = AsyncStream<Signal>.Continuation

    enum Failure: Error, CustomStringConvertible {
        case cliNotFound
        case exited(String)
        case rejected(method: String, message: String)

        var description: String {
            switch self {
            case .cliNotFound: "Couldn't find the `codex` CLI on your login shell's PATH."
            case .exited(let reason): reason
            case .rejected(let method, let message): "Codex rejected \(method): \(message)"
            }
        }

        /// The thread asked for isn't on this Mac. Codex gives it no error code of its own.
        var isMissingThread: Bool {
            if case .rejected(_, let message) = self { message.hasPrefix("no rollout found") } else { false }
        }
    }

    private struct Pending {
        let continuation: CheckedContinuation<Data, any Error>
        /// Routes the thread named in the result here before the caller resumes, so no line for
        /// the new thread arrives unrouted.
        let attach: Inbox?
    }

    private let ledger: ProcessLedger
    private let spawnServer: @Sendable () throws -> ChildProcess
    /// The account's limits, all of them each time any changes. For one consumer.
    nonisolated let rateLimits: AsyncStream<[RateLimitWindow]>
    private let rateLimitSink: AsyncStream<[RateLimitWindow]>.Continuation
    private var limits = CodexRateLimits()
    private var limitReads: Set<RPCID> = []
    private var process: ChildProcess?
    /// The `initialize` handshake of `process`; requests wait for it.
    private var handshake: Task<Void, any Error>?
    private var nextID = 0
    private var pending: [RPCID: Pending] = [:]
    private var threads: [String: Inbox] = [:]
    private struct UnclaimedLine {
        let line: CodexLine
        let deadline: ContinuousClock.Instant
    }
    private var unclaimed: [UnclaimedLine] = []
    private var unclaimedBytes = 0
    private var expiry: Task<Void, Never>?
    private static let unclaimedLineLimit = 256
    private static let unclaimedByteLimit = 1_048_576
    private static let claimWindow: Duration = .seconds(2)

    init(ledger: ProcessLedger, launch: @escaping @Sendable () throws -> ChildProcess = CodexAppServer.launchCodex) {
        self.ledger = ledger
        spawnServer = launch
        (rateLimits, rateLimitSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    static func launchCodex() throws -> ChildProcess {
        guard let executable = LoginEnvironment.which("codex") else { throw Failure.cliNotFound }
        return try ChildProcess.spawn(executable: executable, arguments: ["app-server"],
                                      environment: LoginEnvironment.variables,
                                      directory: FileManager.default.homeDirectoryForCurrentUser)
    }

    var pid: pid_t? { process?.pid }

    /// Starts the server ahead of any request. One that can't start says why on the first request.
    func launch() async { _ = try? await running() }

    /// Sends a request and decodes its result. With `inbox`, the thread the result names is
    /// attached to it.
    func request<R: Decodable>(_ method: String, _ params: some Encodable & Sendable, as _: R.Type,
                               attaching inbox: Inbox? = nil) async throws -> R {
        let child = try await running()
        let data = try await call(child, method, params, attach: inbox)
        let response = try JSONDecoder().decode(RPCResponse<R>.self, from: data)
        if let error = response.error { throw Failure.rejected(method: method, message: error.message) }
        guard let result = response.result else { throw Failure.rejected(method: method, message: "no result") }
        return result
    }

    /// Sends a request whose answer nobody waits for, if the server is up; for cleanup on the way out.
    func post(_ method: String, _ params: some Encodable & Sendable) {
        guard let process else { return }
        nextID += 1
        try? write(process, RequestLine(id: .int(nextID), method: method, params: params))
    }

    func respond(to id: RPCID, _ result: some Encodable & Sendable) throws {
        guard let process else { throw Failure.exited("Codex isn't running.") }
        try write(process, ResultLine(id: id, result: result))
    }

    func reject(_ id: RPCID, _ message: String) {
        guard let process else { return }
        try? write(process, ErrorLine(id: id, error: .init(code: -32601, message: message)))
    }

    func detach(_ threadID: String) {
        threads.removeValue(forKey: threadID)?.finish()
    }

    private func running() async throws -> ChildProcess {
        if process == nil { try spawn() }
        guard let process, let handshake else { throw Failure.exited("Codex isn't running.") }
        try await handshake.value
        guard self.process?.pid == process.pid else { throw Failure.exited("Codex app-server exited while starting.") }
        return process
    }

    private func spawn() throws {
        let child = try spawnServer()
        ledger.record(child.pid)
        process = child
        let (lines, sink) = AsyncStream<ReaderEvent>.makeStream()
        Task.detached {
            let exit = await child.readUntilExit { sink.yield(.line($0)) }
            sink.yield(.exit(exit))
            sink.finish()
        }
        Task.detached { [weak self] in
            for await event in lines {
                switch event {
                case .line(let text): await self?.receive(text)
                case .exit(let exit): await self?.exited(child, exit)
                }
            }
        }
        handshake = Task {
            do {
                _ = try await call(child, "initialize",
                                   InitializeParams(clientInfo: ClientInfo(name: "parabolic", version: "0.1")), attach: nil)
                try write(child, NotificationLine(method: "initialized"))
                refreshLimits()
            } catch {
                child.signalGroup(SIGTERM)
                throw error
            }
        }
    }

    /// `receive` takes the answer rather than a waiting caller, so it can't land on top of an update
    /// that came after it.
    func refreshLimits() {
        guard let process else { return }
        nextID += 1
        limitReads.insert(.int(nextID))
        try? write(process, RequestLine(id: .int(nextID), method: "account/rateLimits/read", params: JSONValue.null))
    }

    /// An account without limits, such as one using an API key, answers with an error.
    private func limitsRead(_ line: CodexLine) {
        guard let read = try? JSONDecoder().decode(RPCResponse<CodexRateLimits.ReadResult>.self, from: line.data).result else { return }
        limits = CodexRateLimits(read)
        rateLimitSink.yield(limits.windows)
    }

    private enum ReaderEvent: Sendable {
        case line(String)
        case exit(ChildProcess.Exit)
    }

    private func call(_ child: ChildProcess, _ method: String, _ params: some Encodable & Sendable,
                      attach: Inbox?) async throws -> Data {
        nextID += 1
        let id = RPCID.int(nextID)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = Pending(continuation: continuation, attach: attach)
            do {
                try write(child, RequestLine(id: id, method: method, params: params))
            } catch {
                pending[id] = nil
                continuation.resume(throwing: error)
            }
        }
    }

    private func receive(_ text: String) {
        guard let line = CodexLine(text) else { return }
        switch line.kind {
        case .response(let id):
            if limitReads.remove(id) != nil { return limitsRead(line) }
            guard let call = pending.removeValue(forKey: id) else { return }
            if let inbox = call.attach,
               let thread = (try? JSONDecoder().decode(RPCResponse<ThreadResult>.self, from: line.data))?.result?.thread.id {
                threads[thread] = inbox
                deliver(takeUnclaimed(for: [thread]), to: inbox)
            }
            call.continuation.resume(returning: line.data)
        case .notification(method: "account/rateLimits/updated"):
            guard let update = line.params(CodexRateLimits.Update.self) else { return }
            limits.merge(update)
            rateLimitSink.yield(limits.windows)
        case .notification(method: "account/updated"):
            // Another account or plan can have other windows, which an update wouldn't clear.
            refreshLimits()
        case .notification, .request:
            guard let thread = line.threadID else { return discard(line) }
            guard let inbox = threads[thread] else { return holdUnclaimed(line) }
            deliver([line], to: inbox)
        }
    }

    private func deliver(_ lines: [CodexLine], to inbox: Inbox) {
        guard !lines.isEmpty else { return }
        var waiting = Array(lines.reversed())
        var ready: [CodexLine] = []
        while let line = waiting.popLast() {
            ready.append(line)
            guard let item = line.item else { continue }
            let claims = Set(item.workingThreads.filter { threads[$0] == nil })
            for thread in claims { threads[thread] = inbox }
            // Send the claiming item before the child's lines, so it has a card and a parser.
            waiting.append(contentsOf: takeUnclaimed(for: claims).reversed())
        }
        if case .terminated = inbox.yield(.lines(ready)) {
            for line in ready { discard(line) }
        }
    }

    private func takeUnclaimed(for claims: Set<String>) -> [CodexLine] {
        guard !claims.isEmpty, !unclaimed.isEmpty else { return [] }
        let now = ContinuousClock.now
        var taken: [CodexLine] = []
        var expired: [CodexLine] = []
        unclaimed.removeAll { entry in
            guard let thread = entry.line.threadID, claims.contains(thread) else { return false }
            if entry.deadline <= now { expired.append(entry.line) } else { taken.append(entry.line) }
            return true
        }
        for line in taken { unclaimedBytes -= line.data.count }
        for line in expired {
            unclaimedBytes -= line.data.count
            discard(line)
        }
        return taken
    }

    private func holdUnclaimed(_ line: CodexLine) {
        let bytes = line.data.count
        guard bytes <= Self.unclaimedByteLimit else { return discard(line) }
        while unclaimed.count >= Self.unclaimedLineLimit || unclaimedBytes + bytes > Self.unclaimedByteLimit {
            dropOldestUnclaimed()
        }
        unclaimed.append(UnclaimedLine(line: line, deadline: ContinuousClock.now + Self.claimWindow))
        unclaimedBytes += bytes
        scheduleExpiry()
    }

    private func scheduleExpiry() {
        guard expiry == nil, let deadline = unclaimed.first?.deadline else { return }
        expiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            await self?.expireUnclaimed()
        }
    }

    private func expireUnclaimed() {
        guard !Task.isCancelled else { return }
        expiry = nil
        let now = ContinuousClock.now
        while let oldest = unclaimed.first, oldest.deadline <= now { dropOldestUnclaimed() }
        scheduleExpiry()
    }

    private func dropOldestUnclaimed() {
        let line = unclaimed.removeFirst().line
        unclaimedBytes -= line.data.count
        discard(line)
    }

    private func discard(_ line: CodexLine) {
        if case .request(let id, let method) = line.kind {
            reject(id, "No Parabolic agent is attached to this thread (\(method)).")
        }
    }

    private func exited(_ child: ChildProcess, _ exit: ChildProcess.Exit) {
        // Tool subprocesses outlive the server in its group; with the server gone nothing would stop them.
        child.signalGroup(SIGKILL)
        ledger.forget(child.pid)
        guard process?.pid == child.pid else { return }
        process = nil
        handshake = nil
        let detail = exit.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = "Codex app-server exited (\(Self.describe(exit.status)))" + (detail.isEmpty ? "" : ":\n\(detail)")
        for call in pending.values { call.continuation.resume(throwing: Failure.exited(reason)) }
        pending.removeAll()
        limitReads.removeAll()
        expiry?.cancel()
        expiry = nil
        unclaimed.removeAll()
        unclaimedBytes = 0
        for inbox in threads.values {
            inbox.yield(.exited(reason))
            inbox.finish()
        }
        threads.removeAll()
    }

    private static func describe(_ status: Int32) -> String {
        let signal = status & 0x7f
        return signal == 0 ? "status \((status >> 8) & 0xff)" : "signal \(signal)"
    }

    private func write(_ child: ChildProcess, _ message: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var line = try encoder.encode(message)
        line.append(0x0A)
        try child.stdin.write(contentsOf: line)
    }
}

private struct RequestLine<P: Encodable>: Encodable {
    let id: RPCID
    let method: String
    let params: P
}

private struct NotificationLine: Encodable {
    let method: String
}

private struct ResultLine<R: Encodable>: Encodable {
    let id: RPCID
    let result: R
}

private struct ErrorLine: Encodable {
    struct Body: Encodable {
        let code: Int
        let message: String
    }
    let id: RPCID
    let error: Body
}

extension CodexAppServer {
    /// Visible model ids, the server's default first.
    func models() async throws -> [ModelOption] {
        var models: [ModelListResult.Model] = []
        var cursor: String?
        repeat {
            let page = try await request("model/list", ModelListParams(cursor: cursor), as: ModelListResult.self)
            models += page.data
            cursor = page.nextCursor
        } while cursor != nil
        let visible = models.filter { $0.hidden != true }
        // Service tiers are listed but no model offers one yet, so fast mode stays unsupported here.
        return (visible.filter { $0.isDefault == true } + visible.filter { $0.isDefault != true }).map { model in
            ModelOption(id: model.id, displayName: model.displayName ?? model.id, detail: model.description,
                        isDefault: model.isDefault == true,
                        efforts: model.supportedReasoningEfforts?.map(\.reasoningEffort) ?? [],
                        defaultEffort: model.defaultReasoningEffort)
        }
    }
}

extension CodexAppServer {
    /// Config errors can echo a submitted value. Never forward their text to the page.
    func connectionRequest<R: Decodable & Sendable>(_ method: String, _ params: some Encodable & Sendable,
                                                     as: R.Type) async throws -> R {
        do {
            return try await request(method, params, as: R.self)
        } catch Failure.cliNotFound {
            throw ConnectionError.cliNotFound
        } catch {
            throw ConnectionError.rejected
        }
    }

    func mcpStatus(project: URL, needsProject: Bool) async throws -> [JSONValue] {
        // A threadless inventory ignores the folder, even after config/read with cwd.
        var thread: String?
        if needsProject {
            let start: JSONValue = ["cwd": .string(project.path), "ephemeral": .bool(true)]
            thread = try await connectionRequest("thread/start", start, as: ThreadResult.self).thread.id
        }
        defer {
            if let thread { post("thread/unsubscribe", ThreadParams(threadId: thread)) }
        }
        var rows: [JSONValue] = []
        var cursor: String?
        repeat {
            let params: JSONValue = ["threadId": thread.map(JSONValue.string) ?? .null,
                                     "cursor": cursor.map(JSONValue.string) ?? .null]
            let page = try await connectionRequest("mcpServerStatus/list", params, as: MCPStatusPage.self)
            rows += page.data
            cursor = page.nextCursor
        } while cursor != nil
        return rows
    }
}
