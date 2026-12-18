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
    static let keepPlanningMessage = "The user wants to keep planning. Stop now and wait for their feedback on the plan."

    private var pending: [String: PermissionRequest] = [:]
    private var contextRequests = 0

    /// Notes a line from the CLI. Returns a request or reply to write at once: a control request we
    /// don't handle gets an error, so the CLI never waits on us for it, and each turn's end asks how
    /// full the context is.
    mutating func receive(_ line: ClaudeLine) -> JSONValue? {
        switch line.type {
        case "control_request":
            guard let id = line.requestID, let request = line.request else { return nil }
            guard request.subtype == "can_use_tool" else {
                return Self.error(requestID: id, message: "Parabolic does not handle control request \(request.subtype)")
            }
            pending[id] = PermissionRequest(id: id, input: request.input ?? .object([:]),
                                            suggestions: request.permissionSuggestions ?? [])
        case "control_cancel_request":
            if let id = line.requestID { pending[id] = nil }
        case "result":
            contextRequests += 1
            return Self.request(id: Self.contextRequestPrefix + String(contextRequests),
                                ["subtype": "get_context_usage", "detail": "summary"])
        default:
            break
        }
        return nil
    }

    /// The reply to a pending request, which is then no longer pending; nil if none is.
    mutating func answer(_ id: ApprovalID, _ decision: ApprovalDecision) -> JSONValue? {
        reply(to: id.raw) { request in
            switch decision {
            case .allowOnce:
                ["behavior": "allow", "updatedInput": request.input]
            case .allowForSession:
                ["behavior": "allow", "updatedInput": request.input,
                 "updatedPermissions": .array(request.suggestions.compactMap(Self.sessionScoped))]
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

    /// The CLI suggests writing rules to the user's settings files; "for session" keeps them in
    /// memory. `setMode` is dropped because it would widen one command into every edit.
    private static func sessionScoped(_ suggestion: JSONValue) -> JSONValue? {
        guard case .object(var fields) = suggestion, fields["type"] != "setMode" else { return nil }
        fields["destination"] = "session"
        return .object(fields)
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
