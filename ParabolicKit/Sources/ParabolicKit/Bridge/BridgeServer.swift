import Darwin
import Foundation

/// The MCP side of one agent's connection: JSON-RPC requests in, responses out.
struct MCPSession: Sendable {
    /// The tools to offer.
    let tools: @Sendable () async -> [BridgeTool]
    /// Runs a tool and returns the text to show the agent; what it throws goes to the agent as a failed call.
    let call: @Sendable (_ tool: String, _ arguments: JSONValue, _ origin: BridgeCallOrigin) async throws(BridgeError) -> String

    /// The response to one line, or nil for a notification, which gets none.
    func answer(_ line: String) async -> JSONValue? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
            return Self.error(-32700, "Parse error", id: .null)
        }
        guard let id = message["id"], let method = message["method"]?.string else { return nil }
        let params = message["params"] ?? .object([:])
        switch method {
        case "initialize":
            // Any version will do: the calls here are the same in all of them.
            return Self.result(["protocolVersion": params["protocolVersion"] ?? "2025-06-18",
                                "capabilities": ["tools": .object([:])],
                                "serverInfo": ["name": .string(BridgeTool.server), "version": "1"]], id: id)
        case "ping":
            return Self.result(.object([:]), id: id)
        case "tools/list":
            return Self.result(["tools": .array(await tools().map(\.definition))], id: id)
        case "tools/call":
            guard let tool = params["name"]?.string else { return Self.error(-32602, "tools/call needs a name", id: id) }
            do throws(BridgeError) {
                return Self.toolResult(try await call(tool, params["arguments"] ?? .object([:]), BridgeCallOrigin(meta: params["_meta"])), isError: false, id: id)
            } catch {
                return Self.toolResult(error.description, isError: true, id: id)
            }
        default:
            return Self.error(-32601, "Method not found: \(method)", id: id)
        }
    }

    private static func result(_ result: JSONValue, id: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func toolResult(_ text: String, isError: Bool, id: JSONValue) -> JSONValue {
        result(["content": .array([["type": "text", "text": .string(text)]]), "isError": .bool(isError)], id: id)
    }

    private static func error(_ code: Double, _ message: String, id: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(code), "message": .string(message)]]
    }
}

/// Listens on a Unix socket for agents' `parabolic-mcp` processes. Each names its agent on the first
/// line and speaks MCP after that.
final class BridgeServer: Sendable {
    typealias Handler = @Sendable (_ caller: AgentID, _ tool: String, _ arguments: JSONValue, _ origin: BridgeCallOrigin) async throws(BridgeError) -> String

    let path: String
    private let source: any DispatchSourceRead

    init(path: String, tools: @escaping @Sendable () async -> [BridgeTool], handler: @escaping Handler) throws {
        self.path = path
        let listener = try Self.listen(at: path)
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: DispatchQueue(label: "Bridge.accept"))
        source.setEventHandler {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            // Writing to an agent that died must fail, not kill the app with SIGPIPE.
            var on: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            Task { await Self.serve(FileHandle(fileDescriptor: connection, closeOnDealloc: true), tools, handler) }
        }
        source.setCancelHandler { close(listener) }
        source.activate()
        self.source = source
    }

    func stop() {
        source.cancel()
        unlink(path)
    }

    private static func listen(at path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        func withAddress(_ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
        }

        // Another copy of the app may be listening; taking its socket would cut its agents off.
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        let isTaken = withAddress { connect(probe, $0, $1) } == 0
        close(probe)
        guard !isTaken else { throw POSIXError(.EADDRINUSE) }

        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // A crash leaves the socket file behind, and bind refuses to reuse one.
        unlink(path)
        let bound = withAddress { bind(listener, $0, $1) }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(listener, 16) == 0 else {
            let code = errno
            close(listener)
            throw POSIXError(.init(rawValue: code) ?? .EIO)
        }
        return listener
    }

    private static func serve(_ connection: FileHandle, _ tools: @escaping @Sendable () async -> [BridgeTool],
                              _ handler: @escaping Handler) async {
        let reader = PipeReader(connection)
        defer { reader.close() }
        var lines = LineSplitter()
        var agent: AgentConnection?
        for await chunk in reader.chunks {
            for line in lines.split(chunk) {
                guard let agent else {
                    guard let caller = UUID(uuidString: line).map(AgentID.init) else { return }
                    agent = AgentConnection(connection, MCPSession(tools: tools) { tool, arguments, origin async throws(BridgeError) in
                        try await handler(caller, tool, arguments, origin)
                    })
                    continue
                }
                await agent.receive(line)
            }
        }
        await agent?.finish()
    }
}

/// One agent's requests. Its tool calls run one at a time, in order. Anything else is answered at
/// once, because a call can wait for the user a long time.
private actor AgentConnection {
    private let connection: FileHandle
    private let session: MCPSession
    private var calls: [JSONValue: Task<Void, Never>] = [:]
    private var last: Task<Void, Never>?

    init(_ connection: FileHandle, _ session: MCPSession) {
        self.connection = connection
        self.session = session
    }

    func receive(_ line: String) async {
        let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8))
        switch message?["method"] {
        case "notifications/cancelled":
            if let id = message?["params"]?["requestId"] { calls[id]?.cancel() }
        case "tools/call":
            guard let id = message?["id"] else { return }
            let previous = last
            let call = Task {
                await previous?.value
                if !Task.isCancelled { await answer(line) }
                calls[id] = nil
            }
            calls[id] = call
            last = call
        default:
            await answer(line)
        }
    }

    func finish() async { await last?.value }

    private func answer(_ line: String) async {
        guard let answer = await session.answer(line), !Task.isCancelled else { return }
        try? connection.write(contentsOf: Data((answer.compactText + "\n").utf8))
    }
}
