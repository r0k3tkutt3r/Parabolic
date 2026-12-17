import Foundation

/// Turns `claude -p --output-format stream-json --include-partial-messages` stdout lines into
/// AgentEvents. A pure value: feed it lines in order, it returns the events each line produces.
public struct ClaudeEventParser: Sendable {
    /// A streamed content block, addressed the way the API addresses it.
    struct BlockKey: Hashable, Sendable {
        let message: String
        let index: Int
        var id: String { "\(message):\(index)" }
    }

    enum BlockKind: Sendable {
        case text, thinking, toolUse, other

        init(_ type: String) {
            switch type {
            case "text": self = .text
            case "thinking", "redacted_thinking": self = .thinking
            case "tool_use": self = .toolUse
            default: self = .other
            }
        }
    }

    enum Turn: Sendable {
        case idle
        case open(interrupted: Bool)
    }

    private var turn = Turn.idle
    private var sessionID: String?
    private var cwd: String?
    /// Blocks seen in the stream whose final copy (the `assistant` line) hasn't arrived yet.
    private var openBlocks: [BlockKey: BlockKind] = [:]

    /// The card for a compaction under way.
    private var compaction: String?
    /// The file each edit still running writes, by tool call.
    private var edits: [String: String] = [:]
    private static let editTools: [String: String] = ["Write": "file_path", "Edit": "file_path",
                                                      "MultiEdit": "file_path", "NotebookEdit": "notebook_path"]

    private static let ignoredTypes: Set<String> = ["rate_limit_event"]
    /// `permission_denied` repeats what the failed tool_result already says, `compact_boundary` the
    /// compaction's status lines, and `task_*` the progress of a subagent or forked command whose
    /// result arrives as its own message.
    private static let ignoredSystemSubtypes: Set<String> = [
        "commands_changed", "thinking_tokens", "permission_denied", "compact_boundary",
        "task_started", "task_progress", "task_updated", "task_notification",
    ]
    private static let ignoredStreamEvents: Set<String> = ["content_block_stop", "message_delta", "message_stop"]
    private static let ignoredDeltas: Set<String> = ["input_json_delta", "signature_delta"]
    static let interruptMarker = "[Request interrupted by user"

    public init() {}

    public mutating func parse(line: String) -> [AgentEvent] {
        parse(ClaudeLine(json: line), raw: line)
    }

    /// For a caller that has already decoded the line; nil means it wasn't valid JSON.
    mutating func parse(_ decoded: ClaudeLine?, raw: String) -> [AgentEvent] {
        guard !raw.allSatisfy(\.isWhitespace) else { return [] }
        guard let decoded else { return [.unknown(type: "invalid-json", raw: raw)] }
        // Subagent (Task tool) internals stream with a parent id; the parent's tool card covers them.
        if decoded.parentToolUseID != nil { return [] }
        return route(decoded, raw: raw)
    }

    private mutating func route(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        switch line.type {
        case "system": system(line, raw: raw)
        case "stream_event": line.event.map { stream($0, message: line.apiMessageID, raw: raw) } ?? []
        case "assistant": line.message.map { opening() + assistant($0, raw: raw) } ?? [.unknown(type: line.type, raw: raw)]
        case "user": line.message.map { opening() + user($0) } ?? [.unknown(type: line.type, raw: raw)]
        case "result": result(line)
        case "control_request": controlRequest(line, raw: raw)
        case "control_response": controlResponse(line)
        case "control_cancel_request":
            line.requestID.map { [.approvalResolved(id: ApprovalID($0), decision: nil)] } ?? [.unknown(type: line.type, raw: raw)]
        case let type where Self.ignoredTypes.contains(type): []
        default: [.unknown(type: line.type, raw: raw)]
        }
    }

    private mutating func opening() -> [AgentEvent] {
        guard case .idle = turn else { return [] }
        turn = .open(interrupted: false)
        return [.status(.working)]
    }

    private func controlRequest(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        guard let id = line.requestID, let request = line.request else { return [.unknown(type: line.type, raw: raw)] }
        guard request.subtype == "can_use_tool", let tool = request.toolName else {
            return [.unknown(type: "control_request/\(request.subtype)", raw: raw)]
        }
        let input = request.input ?? .object([:])
        let detail = [request.description, ToolSummary.overflow(tool: tool, input: input)]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: "\n\n")
        return [.approvalRequested(Approval(id: ApprovalID(id), tool: ToolSummary.mcpTitle(tool) ?? request.displayName ?? tool,
                                            summary: ToolSummary.line(tool: tool, input: input, cwd: cwd),
                                            detail: detail.isEmpty ? nil : detail))]
    }

    /// Only a refused mode switch is news; a granted one is what the app already shows.
    private func controlResponse(_ line: ClaudeLine) -> [AgentEvent] {
        guard let response = line.response, response.subtype == "error",
              response.requestID.hasPrefix(ClaudeControl.modeRequestPrefix) else { return [] }
        return [.permissionMode(.default, reason: response.error)]
    }

    private mutating func status(_ line: ClaudeLine) -> [AgentEvent] {
        // Other modes exist (plan, acceptEdits) that the app can't show yet.
        if let mode = line.permissionMode.flatMap(PermissionMode.init(rawValue:)) {
            return [.permissionMode(mode, reason: nil)]
        }
        if line.status == "compacting" {
            let id = "compact-\(line.uuid ?? UUID().uuidString)"
            compaction = id
            return opening() + [.toolStarted(ToolCall(id: id, name: "Compact", inputJSON: "{}", summary: "Compacting the conversation"))]
        }
        if let result = line.compactResult, let id = compaction {
            compaction = nil
            return [.toolFinished(id: id, result: ToolResult(output: "", isError: result != "success"))]
        }
        return []
    }

    private mutating func system(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        let subtype = line.subtype ?? ""
        if subtype == "init" {
            var events = opening()
            if let cwd = line.cwd { self.cwd = cwd }
            if let id = line.sessionID, id != sessionID {
                sessionID = id
                events.append(.sessionStarted(SessionRef(id: id), model: line.model ?? ""))
            }
            if let status = Self.fastMode(state: line.fastModeState, reason: line.fastModeDisabledReason) {
                events.append(.fastMode(status))
            }
            return events
        }
        if subtype == "status" { return status(line) }
        if Self.ignoredSystemSubtypes.contains(subtype) || subtype.hasPrefix("hook_") { return [] }
        return [.unknown(type: "system/\(subtype)", raw: raw)]
    }

    /// Nil for the ordinary case, off because nobody asked; otherwise on, or refused and why.
    static func fastMode(state: String?, reason: String?) -> FastModeStatus? {
        guard let state else { return nil }
        if state != "off" { return FastModeStatus(isOn: true) }
        switch reason {
        case nil, "sdk_opt_in_required": return nil
        case "extra_usage_disabled":
            return FastModeStatus(isOn: false, unavailableReason: "Fast mode needs extra usage turned on for your Claude account.")
        case let other?:
            return FastModeStatus(isOn: false, unavailableReason: "Claude didn't turn fast mode on (\(other.replacingOccurrences(of: "_", with: " "))).")
        }
    }

    private mutating func stream(_ event: ClaudeLine.StreamEvent, message: String?, raw: String) -> [AgentEvent] {
        switch event.type {
        case "message_start":
            return opening()
        case "content_block_start":
            guard let message, let index = event.index, let block = event.contentBlock else { return [] }
            openBlocks[BlockKey(message: message, index: index)] = BlockKind(block.type)
            return []
        case "content_block_delta":
            guard let delta = event.delta, let message, let index = event.index else { return [] }
            let id = BlockKey(message: message, index: index).id
            switch delta.type ?? "" {
            case "text_delta":
                return delta.text.map { [.assistantDelta(id: id, text: $0)] } ?? []
            case "thinking_delta":
                guard let text = delta.thinking, !text.isEmpty else { return [] }
                return [.reasoningDelta(id: id, text: text)]
            case let type where Self.ignoredDeltas.contains(type):
                return []
            case let type:
                return [.unknown(type: "stream_event/\(type)", raw: raw)]
            }
        case let type where Self.ignoredStreamEvents.contains(type):
            return []
        case let type:
            return [.unknown(type: "stream_event/\(type)", raw: raw)]
        }
    }

    private mutating func assistant(_ message: ClaudeLine.Message, raw: String) -> [AgentEvent] {
        let messageID = message.id ?? UUID().uuidString
        return message.content.blocks.enumerated().flatMap { position, block -> [AgentEvent] in
            let kind = BlockKind(block.type)
            let key = claimBlock(message: messageID, kind: kind) ?? BlockKey(message: messageID, index: position)
            switch kind {
            case .text:
                return [.assistantMessage(id: key.id, text: block.text ?? "")]
            case .thinking:
                // Redacted thinking streams no text, so there is no row to finish.
                guard let text = block.thinking, !text.isEmpty else { return [] }
                return [.reasoningMessage(id: key.id, text: text)]
            case .toolUse:
                let input = block.input ?? .object([:])
                let name = block.name ?? "tool"
                if let field = Self.editTools[name], let path = input[field]?.string { edits[block.id ?? key.id] = path }
                return [.toolStarted(ToolCall(id: block.id ?? key.id, name: name, inputJSON: input.compactText,
                                              summary: ToolSummary.line(tool: name, input: input, cwd: cwd)))]
            case .other:
                return [.unknown(type: "assistant/\(block.type)", raw: raw)]
            }
        }
    }

    /// In partial-message mode each `assistant` line repeats one finished block; match it to the
    /// earliest streamed block of the same kind so the final message reuses the deltas' id.
    private mutating func claimBlock(message: String, kind: BlockKind) -> BlockKey? {
        let key = openBlocks
            .filter { $0.key.message == message && $0.value == kind }
            .map(\.key)
            .min { $0.index < $1.index }
        if let key { openBlocks[key] = nil }
        return key
    }

    private mutating func user(_ message: ClaudeLine.Message) -> [AgentEvent] {
        message.content.blocks.flatMap { block -> [AgentEvent] in
            switch block.type {
            case "tool_result":
                guard let id = block.toolUseID else { return [] }
                let failed = block.isError ?? false
                let edited = edits.removeValue(forKey: id).flatMap { failed ? nil : $0 }
                return (edited.map { [.fileChange(id: id, path: $0, diff: nil)] } ?? [])
                    + [.toolFinished(id: id, result: ToolResult(output: Self.text(of: block.content), isError: failed))]
            case "text" where block.text?.hasPrefix(Self.interruptMarker) == true:
                turn = .open(interrupted: true)
                return []
            default:
                return []
            }
        }
    }

    private static func text(of content: JSONValue?) -> String {
        switch content {
        case .string(let s): s
        case .array(let parts): parts.compactMap { $0["text"]?.string }.joined(separator: "\n")
        case nil, .null: ""
        case let other?: other.compactText
        }
    }

    private mutating func result(_ line: ClaudeLine) -> [AgentEvent] {
        let interrupted = if case .open(interrupted: true) = turn { true } else { line.terminalReason == "aborted_streaming" }
        turn = .idle
        openBlocks = [:]
        guard line.isError != true || interrupted else {
            let message = line.errors?.joined(separator: "\n") ?? line.result ?? line.subtype ?? "error"
            return [.turnFailed(message), .status(.idle)]
        }
        let turnCost = line.modelUsageSinceLastResult.map { $0.values.compactMap(\.costUSD).reduce(0, +) }
        return [
            .turnCompleted(TurnSummary(
                finalText: interrupted ? "" : line.result ?? "",
                inputTokens: line.usage?.totalInput,
                outputTokens: line.usage?.outputTokens,
                costUSD: turnCost ?? line.totalCostUSD,
                durationMs: line.durationMs,
                interrupted: interrupted)),
            .status(.idle),
        ]
    }
}

/// The one-line summary on a tool card: the input field a person scans for, per tool.
enum ToolSummary {
    static let primaryField: [String: String] = [
        "Write": "file_path", "Edit": "file_path", "MultiEdit": "file_path", "Read": "file_path",
        "NotebookEdit": "notebook_path", "Bash": "command", "Grep": "pattern", "Glob": "pattern",
        "WebFetch": "url", "WebSearch": "query", "Task": "description", "Agent": "description",
        "TaskCreate": "subject",
    ]
    static let maxLength = 120

    static func line(tool: String, input: JSONValue, cwd: String?) -> String {
        if let call = BridgeTool(qualifiedName: tool) { return truncated(line(call, input).replacing("\n", with: " ")) }
        guard let field = primaryField[tool], let value = input[field]?.string else {
            return truncated(input.compactText)
        }
        let firstLine = value.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? value
        if field.hasSuffix("_path"), let cwd, firstLine.hasPrefix(cwd + "/") {
            return truncated(String(firstLine.dropFirst(cwd.count + 1)))
        }
        return truncated(firstLine)
    }

    /// The input's primary value in full, when the one-line summary cuts it short.
    static func overflow(tool: String, input: JSONValue) -> String? {
        if isMCP(tool) { return fields(input) }
        let value = primaryField[tool].flatMap { input[$0]?.string } ?? input.compactText
        return value.contains("\n") || value.count > maxLength ? value : nil
    }

    private static func line(_ call: BridgeTool, _ input: JSONValue) -> String {
        func joined(_ keys: String...) -> String { keys.compactMap { input[$0]?.string }.joined(separator: ": ") }
        return switch call {
        case .listAgents: ""
        case .sendMessage: joined("to", "text")
        case .readTranscript: joined("agent")
        case .openPane: joined("kind", "agent", "url")
        case .spawnAgent: joined("harness", "prompt")
        case .browserNavigate: joined("url")
        case .browserRead, .browserSnapshot, .browserScreenshot: ""
        case .browserClick: input["ref"].map { "[\($0.string ?? $0.compactText)]" } ?? ""
        case .browserType: (input["ref"].map { "[\($0.string ?? $0.compactText)] " } ?? "") + joined("text")
        case .browserEval: joined("js")
        }
    }

    static func isMCP(_ tool: String) -> Bool { tool.hasPrefix("mcp__") }

    /// "Send message" for `mcp__parabolic__send_message`, with the server named when it isn't
    /// Parabolic: two can offer the same tool. nil for a tool no MCP server offers.
    static func mcpTitle(_ tool: String) -> String? {
        let rest = tool.dropFirst(5)
        guard isMCP(tool), let split = rest.firstRange(of: "__"), split.upperBound < rest.endIndex else { return nil }
        let server = rest[..<split.lowerBound], words = rest[split.upperBound...].replacing("_", with: " ")
        let title = words.prefix(1).uppercased() + words.dropFirst()
        return server == BridgeTool.server ? title : "\(server): \(title)"
    }

    /// Every argument on a line of its own, so an approval shows all of what it allows.
    private static func fields(_ input: JSONValue) -> String? {
        guard case .object(let fields) = input, !fields.isEmpty else { return nil }
        return fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? $0.value.compactText)" }.joined(separator: "\n")
    }

    private static func truncated(_ s: String) -> String {
        s.count <= maxLength ? s : s.prefix(maxLength - 1) + "…"
    }
}
