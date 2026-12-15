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

    private var pending: [String: PermissionRequest] = [:]

    /// Notes a line from the CLI. Returns a reply to write at once: a control request we don't
    /// handle gets an error, so the CLI never waits on us for it.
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
        default:
            break
        }
        return nil
    }

    /// The reply to a pending request, which is then no longer pending; nil if none is.
    mutating func answer(_ id: ApprovalID, _ decision: ApprovalDecision) -> JSONValue? {
        pending.removeValue(forKey: id.raw).map { Self.response(to: $0, decision) }
    }

    static func response(to request: PermissionRequest, _ decision: ApprovalDecision) -> JSONValue {
        let body: JSONValue = switch decision {
        case .allowOnce:
            ["behavior": "allow", "updatedInput": request.input]
        case .allowForSession:
            ["behavior": "allow", "updatedInput": request.input,
             "updatedPermissions": .array(request.suggestions.compactMap(sessionScoped))]
        case .deny:
            ["behavior": "deny", "message": "The user denied this action."]
        }
        return ["type": "control_response",
                "response": ["subtype": "success", "request_id": .string(request.id), "response": body]]
    }

    /// The CLI suggests writing rules to the user's settings files; "for session" keeps them in
    /// memory. `setMode` is dropped because it would widen one command into every edit.
    private static func sessionScoped(_ suggestion: JSONValue) -> JSONValue? {
        guard case .object(var fields) = suggestion, fields["type"] != "setMode" else { return nil }
        fields["destination"] = "session"
        return .object(fields)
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
