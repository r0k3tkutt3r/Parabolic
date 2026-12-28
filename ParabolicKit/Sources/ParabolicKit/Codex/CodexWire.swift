import Foundation

/// The subset of the `codex app-server` JSON-RPC protocol Parabolic uses, from
/// `codex app-server generate-json-schema` (codex-cli 0.177.4). Decoding is lenient where the
/// protocol is wide: a field Parabolic doesn't read never sinks a line.

enum RPCID: Hashable, Sendable, Codable, CustomStringConvertible {
    case int(Int), string(String)

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Int.self) { self = .int(v) } else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        }
    }

    var description: String {
        switch self {
        case .int(let v): String(v)
        case .string(let v): v
        }
    }
}

/// One line from the server, classified by its JSON-RPC shape and the thread it concerns.
struct CodexLine: Sendable {
    enum Kind: Sendable {
        case response(RPCID)
        case notification(method: String)
        case request(RPCID, method: String)
    }

    let kind: Kind
    /// nil for server-wide messages (account, rate limits, remote control).
    let threadID: String?
    let data: Data

    private struct Head: Decodable {
        struct Scope: Decodable { let threadId: String? }
        let id: RPCID?
        let method: String?
        let params: Scope?

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenient(.id)
            method = c.lenient(.method)
            params = c.lenient(.params)
        }
        enum CodingKeys: CodingKey { case id, method, params }
    }

    init?(_ line: String) {
        let data = Data(line.utf8)
        guard let head = try? JSONDecoder().decode(Head.self, from: data) else { return nil }
        switch (head.id, head.method) {
        case (let id?, nil): kind = .response(id)
        case (nil, let method?): kind = .notification(method: method)
        case (let id?, let method?): kind = .request(id, method: method)
        case (nil, nil): return nil
        }
        threadID = head.params?.threadId
        self.data = data
    }

    var method: String? {
        switch kind {
        case .response: nil
        case .notification(let method), .request(_, let method): method
        }
    }

    var raw: String { String(decoding: data, as: UTF8.self) }

    func params<P: Decodable>(_: P.Type) -> P? {
        (try? JSONDecoder().decode(Envelope<P>.self, from: data))?.params
    }

    /// The item a notification starts or completes.
    var item: ThreadItem? {
        guard method == "item/started" || method == "item/completed" else { return nil }
        return params(ItemNotification.self)?.item
    }

    private struct Envelope<P: Decodable>: Decodable { let params: P }

    /// The request to answer, if this asks whether one of `tools` may run.
    func elicitation(for tools: Set<String>) -> RPCID? {
        guard !tools.isEmpty, case .request(let id, "mcpServer/elicitation/request") = kind,
              let tool = params(ElicitationRequest.self)?.approvedTool, tools.contains(tool) else { return nil }
        return id
    }
}

struct RPCError: Decodable, Error, Sendable {
    let code: Int?
    let message: String
}

struct RPCResponse<R: Decodable>: Decodable {
    let result: R?
    let error: RPCError?
}

// MARK: Requests Parabolic sends

struct ClientInfo: Encodable {
    let name: String
    let version: String
}

struct InitializeParams: Encodable {
    struct Capabilities: Encodable {
        /// Plan mode, questions, and forking up to a turn are experimental.
        let experimentalApi = true
    }
    let clientInfo: ClientInfo
    let capabilities = Capabilities()
}

struct ThreadStartParams: Encodable {
    let cwd: String
    let model: String?
    let approvalPolicy: String
    let approvalsReviewer: String
    let sandbox: String
    let config: JSONValue?
    let developerInstructions: String?
}

struct ThreadResumeParams: Encodable {
    let threadId: String
    let cwd: String
    let model: String?
    let approvalPolicy: String
    let approvalsReviewer: String
    let sandbox: String
    let config: JSONValue?
    let developerInstructions: String?
    /// The turns would only be replayed into a transcript Parabolic already has on disk.
    let excludeTurns = true
}

struct ThreadForkParams: Encodable {
    let threadId: String
    /// nil copies every turn.
    let lastTurnId: String?
    let cwd: String
    let approvalPolicy: String
    let approvalsReviewer: String
    let sandbox: String
    let config: JSONValue?
    let developerInstructions: String?
    let excludeTurns = true
}

/// Asks for the settings in force in a folder, whichever of the user's files they come from.
struct ConfigReadParams: Encodable {
    let cwd: String
}

struct ConfigReadResult: Decodable {
    struct Config: Decodable {
        let developerInstructions: String?

        enum CodingKeys: String, CodingKey { case developerInstructions = "developer_instructions" }
    }
    let config: Config
}

struct ThreadNameParams: Encodable {
    let threadId: String
    let name: String
}

/// One part of a user message.
struct InputItem: Encodable, Equatable {
    let type: String
    var text: String?
    var path: String?

    static func text(_ text: String) -> InputItem { InputItem(type: "text", text: text) }
    static func localImage(_ url: URL) -> InputItem { InputItem(type: "localImage", path: url.path) }
}

struct TurnStartParams: Encodable {
    let threadId: String
    let input: [InputItem]
    var model: String?
    var effort: String?
    var approvalPolicy: String?
    var approvalsReviewer: String?
    /// The mode sticks to the thread, so every turn says which one it runs in.
    var collaborationMode: JSONValue?
}

struct ReviewStartParams: Encodable {
    struct Target: Encodable {
        let type: String
        var instructions: String?
    }
    let threadId: String
    let target: Target
}

struct TurnSteerParams: Encodable {
    let threadId: String
    let expectedTurnId: String
    let input: [InputItem]
}

/// The turn a request belongs to.
struct TurnScope: Decodable {
    let turnId: String?
}

struct TurnParams: Encodable {
    let threadId: String
    let turnId: String
}

struct ThreadParams: Encodable {
    let threadId: String
}

/// Adds items to a thread's history without starting a turn.
struct InjectItemsParams: Encodable {
    struct Item: Encodable {
        struct Content: Encodable { let type = "input_text"; let text: String }
        let type = "message"
        let role: String
        let content: [Content]
    }
    let threadId: String
    let items: [Item]
}

struct ModelListParams: Encodable {
    let cursor: String?
}

struct ApprovalResponse: Encodable {
    let decision: String
}

/// Item id to what the user picked or typed; empty when they declined.
struct UserInputResponse: Encodable {
    struct Answer: Encodable { let answers: [String] }
    let answers: [String: Answer]
}

/// Answers an MCP elicitation, the form an MCP tool's approval takes.
struct ElicitationResponse: Encodable {
    let action: String
    var content: JSONValue?
}

// MARK: Responses Parabolic reads

struct ThreadResult: Decodable {
    struct Thread: Decodable { let id: String }
    let thread: Thread
    let model: String?
}

struct TurnStartResult: Decodable {
    struct Turn: Decodable { let id: String }
    let turn: Turn
}

struct TurnSteerResult: Decodable {
    let turnId: String
}

struct ModelListResult: Decodable {
    struct Model: Decodable {
        let id: String
        let hidden: Bool?
        let isDefault: Bool?
        let displayName: String?
        let description: String?
        let defaultReasoningEffort: String?
        let supportedReasoningEfforts: [Effort]?

        struct Effort: Decodable { let reasoningEffort: String }
    }
    let data: [Model]
    let nextCursor: String?
}

struct Empty: Decodable {}

// MARK: Notifications and server requests the parser reads

struct TurnNotification: Decodable {
    struct Turn: Decodable {
        let id: String
        let status: String
        let error: TurnError?
        let durationMs: Int?
    }
    let turn: Turn
}

struct TurnError: Decodable {
    let message: String
    let additionalDetails: String?
    /// A name, or an object for the kinds that carry more.
    let codexErrorInfo: JSONValue?

    var isUsageLimit: Bool { codexErrorInfo == .string("usageLimitExceeded") }
}

struct ErrorNotification: Decodable {
    let error: TurnError
    let willRetry: Bool
}

struct DeltaNotification: Decodable {
    let itemId: String
    let delta: String
}

struct TokenUsageNotification: Decodable {
    struct Usage: Decodable {
        struct Breakdown: Decodable {
            let inputTokens: Int
            let outputTokens: Int
            let totalTokens: Int?
        }
        let total: Breakdown
        /// The latest request alone, which is what fills the context.
        let last: Breakdown?
        let modelContextWindow: Int?
    }
    let tokenUsage: Usage
}

struct ItemNotification: Decodable {
    let item: ThreadItem
}

/// A `ThreadItem`, flattened: each `type` fills a different subset of these fields.
struct ThreadItem: Decodable {
    struct CommandAction: Decodable {
        let type: String?
        let command: String?
        /// The file a "read" opens.
        let path: String?
    }
    struct FileUpdate: Decodable {
        struct Kind: Decodable { let type: String }
        let path: String
        let kind: Kind?
        let diff: String?
    }

    struct WebAction: Decodable {
        let type: String
        let url: String?
    }

    let type: String
    let id: String
    let text: String?
    let summary: [String]?
    let content: [String]?
    let command: String?
    let cwd: String?
    let commandActions: [CommandAction]?
    let aggregatedOutput: String?
    let exitCode: Int?
    let status: String?
    let changes: [FileUpdate]?
    /// What a review covers on entering review mode, and its findings on leaving.
    let review: String?
    /// An MCP tool call's server, tool, arguments, and what came of it.
    let server: String?
    let tool: String?
    let arguments: JSONValue?
    let result: MCPResult?
    let error: RPCError?
    /// The image a view opened.
    let path: String?
    /// What a web search looked for, and what it did: searched, or opened a page.
    let query: String?
    let action: WebAction?
    /// What a subagent was asked, on which model, and the threads it concerns.
    let prompt: String?
    let model: String?
    let receiverThreadIds: [String]?
    /// The same from models whose subagents have names, as in `/root/tests`, and what happened to this one.
    let agentThreadId: String?
    let agentPath: String?
    let kind: String?

    struct MCPResult: Decodable { let content: [JSONValue] }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        text = c.lenient(.text)
        summary = c.lenient(.summary)
        content = c.lenient(.content)
        command = c.lenient(.command)
        cwd = c.lenient(.cwd)
        commandActions = c.lenient(.commandActions)
        aggregatedOutput = c.lenient(.aggregatedOutput)
        exitCode = c.lenient(.exitCode)
        status = c.lenient(.status)
        changes = c.lenient(.changes)
        review = c.lenient(.review)
        server = c.lenient(.server)
        tool = c.lenient(.tool)
        arguments = c.lenient(.arguments)
        result = c.lenient(.result)
        error = c.lenient(.error)
        path = c.lenient(.path)
        query = c.lenient(.query)
        action = c.lenient(.action)
        prompt = c.lenient(.prompt)
        model = c.lenient(.model)
        receiverThreadIds = c.lenient(.receiverThreadIds)
        agentThreadId = c.lenient(.agentThreadId)
        agentPath = c.lenient(.agentPath)
        kind = c.lenient(.kind)
    }

    enum CodingKeys: CodingKey {
        case type, id, text, summary, content, command, cwd, commandActions, aggregatedOutput, exitCode, status, changes, review
        case server, tool, arguments, result, error, path, query, action
        case prompt, model, receiverThreadIds, agentThreadId, agentPath, kind
    }
}

/// Codex has two ways of running subagents, and the agent's model decides which it gets.
extension ThreadItem {
    /// Whether this gives a subagent work, rather than waiting for one or stopping it.
    var givesWork: Bool {
        switch type {
        case "collabAgentToolCall": ["spawnAgent", "sendInput", "resumeAgent"].contains(tool)
        case "subAgentActivity": ["started", "interacted"].contains(kind)
        default: false
        }
    }

    /// The threads of the subagents this put to work. After a relaunch, one from before can be among them.
    var workingThreads: [String] {
        guard givesWork, status == nil || status == "completed" else { return [] }
        return agentThreadId.map { [$0] } ?? receiverThreadIds ?? []
    }
}

struct CommandApprovalRequest: Decodable {
    let itemId: String
    let approvalId: String?
    let command: String?
    let cwd: String?
    let reason: String?
    let commandActions: [ThreadItem.CommandAction]?
    let networkApprovalContext: NetworkApprovalContext?

    struct NetworkApprovalContext: Decodable { let host: String }
}

struct FileChangeApprovalRequest: Decodable {
    let itemId: String
    let reason: String?
    let grantRoot: String?
}

/// An MCP server's question to the user. Codex asks its own this way too, when a tool needs approval;
/// only those name a tool.
struct ElicitationRequest: Decodable {
    struct Meta: Decodable {
        let kind: String?
        let toolName: String?
        let toolParams: JSONValue?

        enum CodingKeys: String, CodingKey {
            case kind = "codex_approval_kind"
            case toolName = "tool_name"
            case toolParams = "tool_params"
        }
    }
    let serverName: String
    let turnId: String?
    let meta: Meta?

    enum CodingKeys: String, CodingKey {
        case serverName, turnId
        case meta = "_meta"
    }

    var approvedTool: String? {
        guard meta?.kind == "mcp_tool_call" else { return nil }
        return meta?.toolName.map { BridgeTool.qualifiedName(server: serverName, tool: $0) }
    }
}

/// Codex's own reviewer judged an approval that would otherwise have come to the user.
struct AutoReviewNotification: Decodable {
    struct Review: Decodable {
        let status: String
        let rationale: String?
    }
    struct Action: Decodable {
        let command: String?
        let toolName: String?
    }
    let review: Review
    let action: Action?
}

/// What Codex's goal tools are working toward. Token and time counters are left out.
struct GoalNotification: Decodable {
    struct Goal: Decodable, Equatable {
        let threadId: String
        let createdAt: Int
        let objective: String
        let status: String
    }
    let goal: Goal
}

/// The agent's questions for the user.
struct UserInputRequest: Decodable {
    struct Question: Decodable {
        struct Option: Decodable {
            let label: String
            let description: String?
        }
        let id: String
        let header: String?
        let question: String
        let isOther: Bool?
        let options: [Option]?
    }
    let turnId: String
    let questions: [Question]
}

struct ServerRequestResolved: Decodable {
    let requestId: RPCID
}

struct MCPStatusPage: Decodable, Sendable {
    let data: [JSONValue]
    let nextCursor: String?
}

struct MCPConfiguration: Decodable, Sendable {
    struct Config: Decodable {
        let mcp_servers: [String: JSONValue]?
    }

    let config: Config
    let origins: [String: JSONValue]
    var servers: [String: JSONValue] { config.mcp_servers ?? [:] }

    func scope(of name: String) -> Connection.Scope {
        let field = servers[name]?["command"] == nil ? "url" : "command"
        let source = origins["mcp_servers.\(name).\(field)"]?["name"]?["type"]?.string
        return .init(source ?? "unknown")
    }
}

struct ConfigValueWrite: Encodable {
    let keyPath: String
    let value: JSONValue
    let mergeStrategy = "replace"
}
