import Foundation

/// Our side of the CLI's control protocol (`--permission-prompt-tool stdio`): the permission
/// prompts the CLI is waiting on, and the `control_response` lines that answer them.
struct ClaudeControl {
    struct PermissionRequest: Equatable {
        let id: String
        let input: JSONValue
        let suggestions: [JSONValue]
    }

    /// Marks our mode switches, so the parser knows a refused one by its request id.
    static let modeRequestPrefix = "mode-"
    /// Marks our context usage requests, so the parser knows their answers.
    static let contextRequestPrefix = "ctx-"
    /// Marks our usage limit requests.
    static let usageRequestPrefix = "use-"
    static let keepPlanningMessage = "The user wants to keep planning. Stop now and wait for their feedback on the plan."

    private var pending: [String: PermissionRequest] = [:]
    private var meterRequests = 0
    /// Whether the agent itself made each `ready_to_compact` call seen, by the call's id.
    private(set) var marks: [String: Bool] = [:]
    /// The agent's own calls still running. While there is one, the model will be called again this turn.
    private var openCalls: Set<String> = []
    var willCallModelAgain: Bool { !openCalls.isEmpty }

    /// Notes a line from the CLI. Returns the requests and replies to write at once: a control request
    /// we don't handle gets an error, so the CLI never waits on us for it, each response and compaction
    /// asks how full the context is, and each turn's end also how much of the account's limits is used.
    mutating func receive(_ line: ClaudeLine) -> [JSONValue] {
        switch line.type {
        case "control_request":
            guard let id = line.requestID, let request = line.request else { return [] }
            guard request.subtype == "can_use_tool" else {
                return [Self.error(requestID: id, message: "Parabolic does not handle control request \(request.subtype)")]
            }
            pending[id] = PermissionRequest(id: id, input: request.input ?? .object([:]),
                                            suggestions: request.permissionSuggestions ?? [])
        case "control_cancel_request":
            if let id = line.requestID { pending[id] = nil }
        case "assistant":
            let isOwn = line.parentToolUseID == nil
            for block in line.message?.content.blocks ?? [] where block.type == "tool_use" {
                guard let id = block.id else { continue }
                if block.name == BridgeTool.readyToCompact.qualifiedName { marks[id] = isOwn }
                if isOwn { openCalls.insert(id) }
            }
            return isOwn ? [contextRequest()] : []
        case "user":
            openCalls.subtract(line.message?.content.blocks.compactMap(\.toolUseID) ?? [])
        case "system" where line.compactResult != nil:
            return [contextRequest()]
        case "result":
            openCalls = []
            return [contextRequest(), usageRequest()]
        case "rate_limit_event":
            // Only a cue: it doesn't come with every turn, and can be a point off what `/usage` shows.
            return [usageRequest()]
        default:
            break
        }
        return []
    }

    private mutating func contextRequest() -> JSONValue {
        meterRequest(Self.contextRequestPrefix, ["subtype": "get_context_usage", "detail": "summary"])
    }

    /// What the CLI's own `/usage` shows, without its breakdown of what used it.
    mutating func usageRequest() -> JSONValue {
        meterRequest(Self.usageRequestPrefix, ["subtype": "get_usage", "skip_behaviors": .bool(true)])
    }

    private mutating func meterRequest(_ prefix: String, _ request: JSONValue) -> JSONValue {
        meterRequests += 1
        return Self.request(id: prefix + String(meterRequests), request)
    }

    /// The reply to a pending request, which is then no longer pending; nil if none is.
    mutating func answer(_ id: ApprovalID, _ decision: ApprovalDecision) -> JSONValue? {
        reply(to: id.raw) { request in
            switch decision {
            case .allowOnce:
                ["behavior": "allow", "updatedInput": request.input]
            case .allowForSession:
                // With nothing to keep this is a plain allow, as the card would have said.
                Self.sessionRules(request.suggestions).isEmpty
                    ? ["behavior": "allow", "updatedInput": request.input]
                    : ["behavior": "allow", "updatedInput": request.input,
                       "updatedPermissions": .array(Self.sessionRules(request.suggestions))]
            case .deny:
                ["behavior": "deny", "message": "The user denied this action."]
            }
        }
    }

    /// AskUserQuestion takes the answers in its input, keyed by question text, several labels joined.
    mutating func answer(question id: ApprovalID, _ answers: QuestionAnswers?) -> JSONValue? {
        reply(to: id.raw) { request in
            guard let answers, case .object(var input) = request.input else {
                return ["behavior": "deny", "message": "The user chose not to answer."]
            }
            input["answers"] = .object(answers.mapValues { .string($0.joined(separator: ", ")) })
            return ["behavior": "allow", "updatedInput": .object(input)]
        }
    }

    /// Approving leaves plan mode as the CLI's own app does. A bare denial makes the model propose
    /// the plan again at once, so keeping on planning tells it to wait.
    mutating func respond(toPlan id: String, _ decision: PlanDecision) -> JSONValue? {
        reply(to: id) { request in
            switch decision {
            case .approve:
                ["behavior": "allow", "updatedInput": request.input,
                 "updatedPermissions": .array([["type": "setMode", "mode": "default", "destination": "session"]])]
            case .keepPlanning:
                ["behavior": "deny", "message": .string(Self.keepPlanningMessage)]
            }
        }
    }

    private mutating func reply(to id: String, _ body: (PermissionRequest) -> JSONValue) -> JSONValue? {
        pending.removeValue(forKey: id).map { request in
            ["type": "control_response",
             "response": ["subtype": "success", "request_id": .string(request.id), "response": body(request)]]
        }
    }

    /// What "allow for session" sends back, and what `grant(for:)` describes: one list, so the card
    /// cannot promise something else. The CLI suggests writing rules to the user's settings files;
    /// "for session" keeps them in memory.
    static func sessionRules(_ suggestions: [JSONValue]) -> [JSONValue] {
        suggestions.compactMap { suggestion in
            guard case .object(var fields) = suggestion, scopes(of: suggestion) != nil else { return nil }
            fields["destination"] = "session"
            return .object(fields)
        }
    }

    /// nil when no suggestion survives, which is when the session button has nothing to offer.
    static func grant(for suggestions: [JSONValue]) -> Grant? {
        let scopes = sessionRules(suggestions).flatMap { scopes(of: $0) ?? [] }
        return scopes.isEmpty ? nil : Grant(scopes)
    }

    /// What a suggestion would allow; nil for one that is never sent. That is anything we can't put
    /// into words, and `setMode`, which would widen one command into every edit.
    private static func scopes(of suggestion: JSONValue) -> [Grant.Scope]? {
        switch suggestion["type"]?.string {
        case "addRules" where suggestion["behavior"]?.string == "allow":
            guard case .array(let rules)? = suggestion["rules"], !rules.isEmpty else { return nil }
            let scopes = rules.compactMap(scope)
            return scopes.count == rules.count ? scopes : nil
        case "addDirectories":
            guard case .array(let paths)? = suggestion["directories"], !paths.isEmpty else { return nil }
            let folders = paths.compactMap { $0.string.map(Grant.Scope.folder) }
            return folders.count == paths.count ? folders : nil
        default:
            return nil
        }
    }

    private static func scope(of rule: JSONValue) -> Grant.Scope? {
        guard let tool = rule["toolName"]?.string else { return nil }
        let name = ToolSummary.mcpTitle(tool) ?? tool
        guard let pattern = rule["ruleContent"]?.string, !pattern.isEmpty, pattern != "*" else { return .tool(name) }
        return .rule(tool: name, pattern: pattern)
    }

    static func request(id: String, _ request: JSONValue) -> JSONValue {
        ["type": "control_request", "request_id": .string(id), "request": request]
    }

    static func error(requestID: String, message: String) -> JSONValue {
        ["type": "control_response",
         "response": ["subtype": "error", "request_id": .string(requestID), "error": .string(message)]]
    }

    static func encode(_ message: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(message)
    }
}

extension ClaudeControl {
    static func connectionRequest(_ subtype: String, server: String? = nil, enabled: Bool? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["subtype": .string(subtype)]
        if let server { fields["serverName"] = .string(server) }
        if subtype == "mcp_authenticate" { fields["noBrowser"] = .bool(true) }
        if let enabled { fields["enabled"] = .bool(enabled) }
        return request(id: subtype, .object(fields))
    }

    static func connectionReply(_ message: JSONValue, to id: String) throws -> JSONValue? {
        guard message["type"] == "control_response", let reply = message["response"],
              reply["request_id"]?.string == id else { return nil }
        guard reply["subtype"] == "success" else { throw ConnectionError.rejected }
        return reply["response"] ?? [:]
    }
}
