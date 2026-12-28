import Foundation

/// Any JSON value, for the free-form parts of the wire format (tool inputs, tool results).
enum JSONValue: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { o[key] } else { nil }
    }

    var string: String? {
        if case .string(let s) = self { s } else { nil }
    }

    var array: [JSONValue]? {
        if case .array(let a) = self { a } else { nil }
    }

    var number: Double? {
        if case .number(let n) = self { n } else { nil }
    }

    var compactText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
}

extension KeyedDecodingContainer {
    /// nil when the key is missing or holds an unexpected type, so one odd field can't sink a line.
    func lenient<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}

/// One stdout line of `claude --output-format stream-json`, decoded loosely: only `type` is
/// required, because each type uses a different subset of fields and reuses names
/// (`message` is an object on `assistant` lines and a string on `system/permission_denied`).
struct ClaudeLine: Decodable {
    let type: String
    let subtype: String?
    let sessionID: String?
    let model: String?
    let cwd: String?
    let fastModeState: String?
    let fastModeDisabledReason: String?
    let parentToolUseID: String?
    /// Stream lines carry their message id beside the event, not inside it.
    let apiMessageID: String?
    let event: StreamEvent?
    let message: Message?
    let isError: Bool?
    let result: String?
    let errors: [String]?
    let terminalReason: String?
    /// On the `assistant` and `result` lines of a turn an API error ended: the error's kind, when the
    /// CLI has a name for it, and its HTTP status.
    let apiError: String?
    let apiErrorStatus: Int?
    let apiErrorParams: ErrorParams?
    /// On `rate_limit_event` lines.
    let rateLimitInfo: RateLimitInfo?
    let durationMs: Int?
    let totalCostUSD: Double?
    let usage: Usage?
    let modelUsageSinceLastResult: [String: ModelUsage]?
    /// Set on `control_request` and `control_cancel_request` lines.
    let requestID: String?
    let request: ControlRequest?
    /// The CLI's answer to a control request of ours.
    let response: ControlResponse?
    /// The mode now in force, on `system/status` lines that report a change.
    let permissionMode: String?
    /// On `system/status`: "compacting" while the conversation is summarized, then the result.
    let status: String?
    let compactResult: String?
    let compactError: String?
    /// On `result`: the slash command the turn was, as in "compact". It is there however the command went.
    let localCommand: String?
    /// Set on an `assistant` line that is a slash command's own output rather than the model's words.
    let localCommandSource: String?
    let uuid: String?
    /// The CLI's echo of something it did itself, such as a local command's output; not a turn.
    let isReplay: Bool?
    /// On `system/task_*` lines.
    let task: TaskInfo?
    /// On a subagent's own lines, the id of its task.
    let agentID: String?
    /// On the `user` line that answers a call which launched a subagent.
    let launch: Launch?

    init?(json: String) {
        guard let line = try? JSONDecoder().decode(ClaudeLine.self, from: Data(json.utf8)) else { return nil }
        self = line
    }

    enum CodingKeys: String, CodingKey {
        case type, subtype, model, cwd, event, message, result, errors, usage, request, response, permissionMode, status, uuid, isReplay
        case compactResult = "compact_result"
        case compactError = "compact_error"
        case localCommand = "local_command"
        case localCommandSource = "local_command_source"
        case requestID = "request_id"
        case sessionID = "session_id"
        case parentToolUseID = "parent_tool_use_id"
        case agentID = "agent_id"
        case launch = "tool_use_result"
        case apiMessageID = "api_message_id"
        case isError = "is_error"
        case apiError = "api_error"
        case apiErrorStatus = "api_error_status"
        case apiErrorParams = "api_error_params"
        case rateLimitInfo = "rate_limit_info"
        case terminalReason = "terminal_reason"
        case durationMs = "duration_ms"
        case totalCostUSD = "total_cost_usd"
        case modelUsageSinceLastResult = "model_usage_since_last_result"
        case fastModeState = "fast_mode_state"
        case fastModeDisabledReason = "fast_mode_disabled_reason"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        subtype = c.lenient(.subtype)
        sessionID = c.lenient(.sessionID)
        model = c.lenient(.model)
        cwd = c.lenient(.cwd)
        fastModeState = c.lenient(.fastModeState)
        fastModeDisabledReason = c.lenient(.fastModeDisabledReason)
        parentToolUseID = c.lenient(.parentToolUseID)
        apiMessageID = c.lenient(.apiMessageID)
        event = c.lenient(.event)
        message = c.lenient(.message)
        isError = c.lenient(.isError)
        result = c.lenient(.result)
        errors = c.lenient(.errors)
        terminalReason = c.lenient(.terminalReason)
        apiError = c.lenient(.apiError)
        apiErrorStatus = c.lenient(.apiErrorStatus)
        apiErrorParams = c.lenient(.apiErrorParams)
        rateLimitInfo = c.lenient(.rateLimitInfo)
        durationMs = c.lenient(.durationMs)
        totalCostUSD = c.lenient(.totalCostUSD)
        usage = c.lenient(.usage)
        modelUsageSinceLastResult = c.lenient(.modelUsageSinceLastResult)
        requestID = c.lenient(.requestID)
        request = c.lenient(.request)
        response = c.lenient(.response)
        permissionMode = c.lenient(.permissionMode)
        status = c.lenient(.status)
        compactResult = c.lenient(.compactResult)
        compactError = c.lenient(.compactError)
        localCommand = c.lenient(.localCommand)
        localCommandSource = c.lenient(.localCommandSource)
        uuid = c.lenient(.uuid)
        isReplay = c.lenient(.isReplay)
        task = type == "system" && subtype?.hasPrefix("task_") == true ? try? TaskInfo(from: decoder) : nil
        agentID = c.lenient(.agentID)
        launch = c.lenient(.launch)
    }

    struct TaskInfo: Decodable {
        let id: String
        let kind: String?
        /// The call that started this run of the task, which for a subagent run again is not its first.
        let toolUseID: String?
        let parentID: String?
        let title: String?
        let subagentType: String?
        /// Housekeeping the CLI runs for itself.
        let isAmbient: Bool?
        /// The new status, on `task_updated`; `task_notification` has it at the top level.
        let patch: JSONValue?

        enum CodingKeys: String, CodingKey {
            case id = "task_id"
            case kind = "task_type"
            case toolUseID = "tool_use_id"
            case parentID = "parent_task_id"
            case title = "description"
            case subagentType = "subagent_type"
            case isAmbient = "ambient"
            case patch
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = c.lenient(.kind)
            toolUseID = c.lenient(.toolUseID)
            parentID = c.lenient(.parentID)
            title = c.lenient(.title)
            subagentType = c.lenient(.subagentType)
            isAmbient = c.lenient(.isAmbient)
            patch = c.lenient(.patch)
        }
    }

    struct Launch: Decodable {
        let agentId: String
        let resolvedModel: String
    }

    struct ErrorParams: Decodable {
        let rateLimitInfo: RateLimitInfo?

        enum CodingKeys: String, CodingKey { case rateLimitInfo = "rate_limit_info" }
    }

    struct RateLimitInfo: Decodable {
        let status: String?
        /// Seconds since 1970. A refusal without it is the server's own load, not the account's usage.
        let resetsAt: Double?
        let isUsingOverage: Bool?

        /// When the limit that refused the request resets; nil when none did.
        var refusedUntil: Date? {
            guard status == "rejected", isUsingOverage != true else { return nil }
            return resetsAt.map(Date.init(timeIntervalSince1970:))
        }
    }

    struct ControlResponse: Decodable {
        let subtype: String
        let requestID: String
        let error: String?
        /// The answer's fields Parabolic reads; the CLI sends many more.
        let body: Body?

        struct Body: Decodable {
            let totalTokens: Int?
            let maxTokens: Int?
            let rateLimits: [String: JSONValue]?

            enum CodingKeys: String, CodingKey {
                case totalTokens, maxTokens
                case rateLimits = "rate_limits"
            }
        }

        enum CodingKeys: String, CodingKey {
            case subtype, error
            case requestID = "request_id"
            case body = "response"
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            subtype = try c.decode(String.self, forKey: .subtype)
            requestID = try c.decode(String.self, forKey: .requestID)
            error = c.lenient(.error)
            body = c.lenient(.body)
        }
    }

    /// What the CLI asks of us. `can_use_tool` is the only subtype seen so far.
    struct ControlRequest: Decodable {
        let subtype: String
        let toolName: String?
        let toolUseID: String?
        let displayName: String?
        let input: JSONValue?
        let description: String?
        let permissionSuggestions: [JSONValue]?

        enum CodingKeys: String, CodingKey {
            case subtype, input, description
            case toolName = "tool_name"
            case toolUseID = "tool_use_id"
            case displayName = "display_name"
            case permissionSuggestions = "permission_suggestions"
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            subtype = try c.decode(String.self, forKey: .subtype)
            toolName = c.lenient(.toolName)
            toolUseID = c.lenient(.toolUseID)
            displayName = c.lenient(.displayName)
            input = c.lenient(.input)
            description = c.lenient(.description)
            permissionSuggestions = c.lenient(.permissionSuggestions)
        }
    }

    struct StreamEvent: Decodable {
        let type: String
        let index: Int?
        let message: MessageStart?
        let contentBlock: Block?
        let delta: Delta?

        enum CodingKeys: String, CodingKey {
            case type, index, message, delta
            case contentBlock = "content_block"
        }
    }

    struct MessageStart: Decodable {
        let id: String
    }

    struct Delta: Decodable {
        let type: String?
        let text: String?
        let thinking: String?
    }

    struct Message: Decodable {
        let id: String?
        let content: Content
        let model: String?
    }

    enum Content: Decodable {
        case text(String)
        case blocks([Block])

        init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s) } else { self = .blocks(try c.decode([Block].self)) }
        }

        var blocks: [Block] {
            if case .blocks(let b) = self { b } else { [] }
        }
    }

    struct Block: Decodable {
        let type: String
        let id: String?
        let name: String?
        let input: JSONValue?
        let text: String?
        let thinking: String?
        let toolUseID: String?
        let content: JSONValue?
        let isError: Bool?

        enum CodingKeys: String, CodingKey {
            case type, id, name, input, text, thinking, content
            case toolUseID = "tool_use_id"
            case isError = "is_error"
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = try c.decode(String.self, forKey: .type)
            id = c.lenient(.id)
            name = c.lenient(.name)
            input = c.lenient(.input)
            text = c.lenient(.text)
            thinking = c.lenient(.thinking)
            toolUseID = c.lenient(.toolUseID)
            content = c.lenient(.content)
            isError = c.lenient(.isError)
        }
    }

    struct Usage: Decodable {
        let inputTokens: Int?
        let cacheCreationInputTokens: Int?
        let cacheReadInputTokens: Int?
        let outputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case outputTokens = "output_tokens"
        }

        var totalInput: Int {
            (inputTokens ?? 0) + (cacheCreationInputTokens ?? 0) + (cacheReadInputTokens ?? 0)
        }
    }

    struct ModelUsage: Decodable {
        let costUSD: Double?
    }
}
