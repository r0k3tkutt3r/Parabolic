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

    var compactText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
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
    let parentToolUseID: String?
    /// Stream lines carry their message id beside the event, not inside it.
    let apiMessageID: String?
    let event: StreamEvent?
    let message: Message?
    let isError: Bool?
    let result: String?
    let errors: [String]?
    let terminalReason: String?
    let durationMs: Int?
    let totalCostUSD: Double?
    let usage: Usage?
    let modelUsageSinceLastResult: [String: ModelUsage]?

    enum CodingKeys: String, CodingKey {
        case type, subtype, model, cwd, event, message, result, errors, usage
        case sessionID = "session_id"
        case parentToolUseID = "parent_tool_use_id"
        case apiMessageID = "api_message_id"
        case isError = "is_error"
        case terminalReason = "terminal_reason"
        case durationMs = "duration_ms"
        case totalCostUSD = "total_cost_usd"
        case modelUsageSinceLastResult = "model_usage_since_last_result"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        subtype = c.lenient(.subtype)
        sessionID = c.lenient(.sessionID)
        model = c.lenient(.model)
        cwd = c.lenient(.cwd)
        parentToolUseID = c.lenient(.parentToolUseID)
        apiMessageID = c.lenient(.apiMessageID)
        event = c.lenient(.event)
        message = c.lenient(.message)
        isError = c.lenient(.isError)
        result = c.lenient(.result)
        errors = c.lenient(.errors)
        terminalReason = c.lenient(.terminalReason)
        durationMs = c.lenient(.durationMs)
        totalCostUSD = c.lenient(.totalCostUSD)
        usage = c.lenient(.usage)
        modelUsageSinceLastResult = c.lenient(.modelUsageSinceLastResult)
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
