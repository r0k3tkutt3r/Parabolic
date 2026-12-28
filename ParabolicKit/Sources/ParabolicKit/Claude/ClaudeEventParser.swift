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
    private var compactError: String?
    /// What slash commands said this turn, held back until the `result` line names the command.
    private var commandOutput: [AgentEvent] = []
    /// The lines that said it. A later compaction repeats them.
    private var commandLines: Set<String> = []
    /// The file each edit still running writes, by tool call.
    private var edits: [String: String] = [:]
    private static let editTools: [String: String] = ["Write": "file_path", "Edit": "file_path",
                                                      "MultiEdit": "file_path", "NotebookEdit": "notebook_path"]

    /// AskUserQuestion and ExitPlanMode calls get no tool card: their question or plan card is the record.
    private var cardTools: Set<String> = []
    private static let cardToolNames: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
    private var todos = ClaudeTodos()
    /// Subagents as last reported, by the call that started each.
    private var subagents: [String: Subagent] = [:]
    /// The same calls by task id, which a subagent keeps when a later message runs it again.
    private var taskCalls: [String: String] = [:]
    /// Which subagent made each call that one made.
    private var callParents: [String: String] = [:]
    private var messageCalls: Set<String> = []
    /// Subagents of an earlier process run again, by task id, until a line of theirs names their first call.
    private var resuming: [String: ClaudeLine.TaskInfo] = [:]
    /// When the usage limit that refused the last request resets.
    private var limitResetsAt: Date?
    private static let usageLimitError = "usage_limit_reached"
    /// The last line of the conversation's chain, which a branch can be cut after.
    private var lastEntry: String?

    /// `permission_denied` repeats what the failed tool_result already says, `compact_boundary` the
    /// compaction's status lines, and `task_progress` what a subagent's own lines show. Renames are
    /// the app's own.
    private static let ignoredSystemSubtypes: Set<String> = [
        "commands_changed", "thinking_tokens", "permission_denied", "compact_boundary",
        "task_progress", "background_tasks_changed",
        "session_title_changed", "permission_check_status",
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
        if let parent = decoded.parentToolUseID, decoded.type != "control_request" {
            return subagent(decoded, parent: parent) + launched(decoded)
        }
        if decoded.type == "assistant" || decoded.type == "user", decoded.isReplay != true, let uuid = decoded.uuid {
            lastEntry = uuid
        }
        return route(decoded, raw: raw) + launched(decoded)
    }

    private mutating func route(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        switch line.type {
        case "system": system(line, raw: raw)
        case "stream_event": line.event.map { stream($0, message: line.apiMessageID, raw: raw) } ?? []
        case "assistant" where line.apiError == Self.usageLimitError: refused(line)
        case "assistant" where line.localCommandSource != nil: commandSaid(line, raw: raw)
        case "assistant": line.message.map { opening() + assistant($0, raw: raw) } ?? [.unknown(type: line.type, raw: raw)]
        case "user": line.message.map { (line.isReplay == true ? [] : opening()) + user($0) } ?? [.unknown(type: line.type, raw: raw)]
        case "result": result(line)
        case "control_request": controlRequest(line, raw: raw)
        case "control_response": controlResponse(line)
        case "control_cancel_request":
            line.requestID.map { [.approvalResolved(id: ApprovalID($0), decision: nil)] } ?? [.unknown(type: line.type, raw: raw)]
        case "rate_limit_event": rateLimit(line)
        case "command_lifecycle": []
        default: [.unknown(type: line.type, raw: raw)]
        }
    }

    private mutating func commandSaid(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        guard let message = line.message, commandLines.insert(line.uuid ?? UUID().uuidString).inserted else { return [] }
        commandOutput += assistant(message, raw: raw)
        return opening()
    }

    private mutating func opening() -> [AgentEvent] {
        guard case .idle = turn else { return [] }
        turn = .open(interrupted: false)
        return [.status(.working)]
    }

    /// The figures aren't read from here: ClaudeControl asks for them.
    private mutating func rateLimit(_ line: ClaudeLine) -> [AgentEvent] {
        limitResetsAt = line.rateLimitInfo?.refusedUntil
        return []
    }

    /// The CLI words a usage limit as a message of the agent's; the result line says the same.
    private mutating func refused(_ line: ClaudeLine) -> [AgentEvent] {
        limitResetsAt = line.apiErrorParams?.rateLimitInfo?.refusedUntil ?? limitResetsAt
        return opening()
    }

    /// A 429 alone can be the server's own load, which passes in moments.
    private func hitUsageLimit(_ line: ClaudeLine) -> Bool {
        line.apiError == Self.usageLimitError || (line.apiErrorStatus == 429 && limitResetsAt != nil)
    }

    /// A subagent's own words stay inside it; its tool calls nest under the call that started it.
    private mutating func subagent(_ line: ClaudeLine, parent: String) -> [AgentEvent] {
        let blocks = line.message?.content.blocks ?? []
        let seen = resumed(line.agentID, firstCalledBy: parent) + runs(parent, on: line.message?.model)
        switch line.type {
        case "assistant": return seen + blocks.compactMap { $0.type == "tool_use" ? toolStarted($0, id: $0.id, parent: parent) : nil }
        case "user": return seen + blocks.flatMap { $0.type == "tool_result" ? toolFinished($0) : [] }
        default: return seen
        }
    }

    /// Follows the CLI's subagent tasks. The call that starts one can return long before it ends.
    private mutating func task(_ line: ClaudeLine) -> [AgentEvent] {
        guard let task = line.task else { return [] }
        if line.subtype == "task_started" { return started(task) }
        let status: Subagent.Status? = switch task.patch?["status"]?.string ?? line.status {
        case "completed": .completed
        case "failed": .failed
        case "killed", "stopped": .stopped
        default: nil
        }
        guard let status, let call = taskCalls[task.id], var subagent = subagents[call] else { return [] }
        subagent.status = status
        return report(subagent)
    }

    private mutating func started(_ task: ClaudeLine.TaskInfo) -> [AgentEvent] {
        guard task.kind == "local_agent", task.isAmbient != true, let call = task.toolUseID else { return [] }
        if let first = taskCalls[task.id], var again = subagents[first] {
            again.status = .running
            return report(again)
        }
        // Run again by a message, so this call is not the one that started it.
        if messageCalls.contains(call) {
            resuming[task.id] = task
            return []
        }
        return adopt(task, as: call)
    }

    private mutating func resumed(_ taskID: String?, firstCalledBy call: String) -> [AgentEvent] {
        guard let taskID, let task = resuming.removeValue(forKey: taskID) else { return [] }
        return adopt(task, as: call)
    }

    private mutating func adopt(_ task: ClaudeLine.TaskInfo, as call: String) -> [AgentEvent] {
        taskCalls[task.id] = call
        // A subagent's own subagents' lines aren't streamed, so deeper ones are known by the parent task alone.
        let parent = callParents[call] ?? task.parentID.flatMap { taskCalls[$0] }
        return report(Subagent(id: call, parentID: parent, title: task.title ?? task.subagentType ?? "Subagent"))
    }

    /// The launching call's result names the model, the only word of it for a subagent whose lines aren't streamed.
    private mutating func launched(_ line: ClaudeLine) -> [AgentEvent] {
        guard let launch = line.launch, let call = taskCalls[launch.agentId], subagents[call]?.model == nil else { return [] }
        return runs(call, on: launch.resolvedModel)
    }

    private mutating func runs(_ call: String, on model: String?) -> [AgentEvent] {
        // The CLI words its own errors as messages of the model `<synthetic>`.
        guard let model, !model.hasPrefix("<"), var subagent = subagents[call] else { return [] }
        subagent.model = model
        return report(subagent)
    }

    /// Nothing when it stands as last reported, so an end is told once.
    private mutating func report(_ subagent: Subagent) -> [AgentEvent] {
        guard subagents[subagent.id] != subagent else { return [] }
        subagents[subagent.id] = subagent
        return [.subagent(subagent)]
    }

    /// The windows `/usage` lists. The answer has other, unrelated entries beside them.
    static func windows(_ limits: [String: JSONValue]) -> [RateLimitWindow] {
        let named = limits.keys.filter { $0.hasPrefix("five_hour") || $0.hasPrefix("seven_day") }.sorted().compactMap { name -> RateLimitWindow? in
            guard let percent = limits[name]?["utilization"]?.number else { return nil }
            return RateLimitWindow(name: name, title: title(ofWindow: name), utilization: percent / 100,
                                   resetsAt: limits[name]?["resets_at"]?.string.flatMap(date), isLimited: percent >= 100,
                                   coversOneModel: ["five_hour", "seven_day"].contains(name) ? nil : true)
        }
        return modelWindows(limits).reduce(into: named) { windows, window in
            if !windows.contains(where: { $0.title == window.title }) { windows.append(window) }
        }
    }

    /// Weekly limits of one model, listed as rows. The `limits` rows are documented. No filled
    /// `model_scoped` has been seen, so a row there counts only if it reads like one of those.
    private static func modelWindows(_ limits: [String: JSONValue]) -> [RateLimitWindow] {
        let rows = limits["limits"]?.array?.filter { $0["kind"]?.string == "weekly_scoped" } ?? []
        return (rows + (limits["model_scoped"]?.array ?? [])).compactMap { row -> RateLimitWindow? in
            let model = row["scope"]?["model"] ?? row["model"]
            guard let label = model?["display_name"]?.string ?? row["display_name"]?.string ?? model?.string,
                  let percent = row["percent"]?.number ?? row["utilization"]?.number else { return nil }
            return RateLimitWindow(name: "weekly_scoped/\(label)", title: "Weekly \(label)", utilization: percent / 100,
                                   resetsAt: row["resets_at"]?.string.flatMap(date), isLimited: percent >= 100, coversOneModel: true)
        }
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    /// Weekly limits of one model are named after it, as in `seven_day_opus`.
    private static func title(ofWindow name: String) -> String {
        name.replacing("five_hour", with: "5-hour").replacing("seven_day", with: "weekly")
            .split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private func controlRequest(_ line: ClaudeLine, raw: String) -> [AgentEvent] {
        guard let id = line.requestID, let request = line.request else { return [.unknown(type: line.type, raw: raw)] }
        guard request.subtype == "can_use_tool", let tool = request.toolName else {
            return [.unknown(type: "control_request/\(request.subtype)", raw: raw)]
        }
        let input = request.input ?? .object([:])
        let owner = line.parentToolUseID ?? request.toolUseID.flatMap { callParents[$0] }
        switch tool {
        case "AskUserQuestion": return [.questionAsked(Self.question(id: id, input, subagent: owner))]
        case "ExitPlanMode": return [.planProposed(ProposedPlan(id: id, text: input["plan"]?.string ?? "", reply: .request))]
        default: break
        }
        return [.approvalRequested(Approval(id: ApprovalID(id), tool: ToolSummary.mcpTitle(tool) ?? request.displayName ?? tool,
                                            summary: ToolSummary.line(tool: tool, input: input, cwd: cwd),
                                            detail: ToolSummary.overflow(tool: tool, input: input),
                                            note: request.description.flatMap { $0.isEmpty ? nil : $0 },
                                            grant: ClaudeControl.grant(for: request.permissionSuggestions ?? []),
                                            call: request.toolUseID, subagent: owner))]
    }

    /// Each question is keyed by its text, which is how the CLI takes the answers back.
    private static func question(id: String, _ input: JSONValue, subagent: String?) -> Question {
        guard case .array(let questions)? = input["questions"] else {
            return Question(id: ApprovalID(id), items: [], subagent: subagent)
        }
        return Question(id: ApprovalID(id), items: questions.compactMap { question in
            guard let prompt = question["question"]?.string else { return nil }
            let options: [JSONValue] = if case .array(let list)? = question["options"] { list } else { [] }
            return Question.Item(id: prompt, header: question["header"]?.string ?? "", prompt: prompt,
                                 options: options.compactMap { option in
                                     option["label"]?.string.map { Question.Option(label: $0, detail: option["description"]?.string ?? "") }
                                 },
                                 multiSelect: question["multiSelect"] == .bool(true), allowsOther: true)
        }, subagent: subagent)
    }

    /// Of our own requests' answers, meter readings and a refused mode switch are news; a granted
    /// switch is what the app already shows.
    private func controlResponse(_ line: ClaudeLine) -> [AgentEvent] {
        guard let response = line.response else { return [] }
        if response.requestID.hasPrefix(ClaudeControl.contextRequestPrefix) {
            guard let used = response.body?.totalTokens else { return [] }
            return [.contextUsage(ContextUsage(usedTokens: used, windowTokens: response.body?.maxTokens))]
        }
        if response.requestID.hasPrefix(ClaudeControl.usageRequestPrefix) {
            let windows = Self.windows(response.body?.rateLimits ?? [:])
            return windows.isEmpty ? [] : [.rateLimits(windows)]
        }
        guard response.subtype == "error", response.requestID.hasPrefix(ClaudeControl.modeRequestPrefix) else { return [] }
        return [.permissionMode(.default, reason: response.error)]
    }

    private mutating func status(_ line: ClaudeLine) -> [AgentEvent] {
        // Modes the app doesn't offer (bypassPermissions, dontAsk) aren't shown.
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
            compactError = result == "success" ? nil : line.compactError ?? "Claude couldn't compact the conversation."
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
        if ["task_started", "task_updated", "task_notification"].contains(subtype) { return task(line) }
        if subtype == "ui_log", let log = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)),
           let text = log["text"]?.string {
            return [.notice([log["plugin"]?.string, text].compactMap(\.self).joined(separator: ": "))]
        }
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
                let id = block.id ?? key.id
                if let name = block.name, Self.cardToolNames.contains(name) {
                    cardTools.insert(id)
                    return []
                }
                todos.started(id, name: block.name ?? "", input: block.input ?? .object([:]))
                return toolStarted(block, id: id, parent: nil).map { [$0] } ?? []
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

    private mutating func toolStarted(_ block: ClaudeLine.Block, id: String?, parent: String?) -> AgentEvent? {
        guard let id else { return nil }
        let input = block.input ?? .object([:])
        let name = block.name ?? "tool"
        if let field = Self.editTools[name], let path = input[field]?.string { edits[id] = path }
        if let parent { callParents[id] = parent }
        if name == "SendMessage" { messageCalls.insert(id) }
        return .toolStarted(ToolCall(id: id, name: name, inputJSON: input.compactText,
                                     summary: ToolSummary.line(tool: name, input: input, cwd: cwd), parentID: parent))
    }

    private mutating func toolFinished(_ block: ClaudeLine.Block) -> [AgentEvent] {
        guard let id = block.toolUseID else { return [] }
        let failed = block.isError ?? false
        let output = Self.text(of: block.content)
        let edited = edits.removeValue(forKey: id).flatMap { failed ? nil : $0 }
        return (edited.map { [.fileChange(id: id, path: $0, diff: nil)] } ?? [])
            + [.toolFinished(id: id, result: ToolResult(output: output, isError: failed))]
            + (todos.finished(id, output: output, failed: failed).map { [.todos($0)] } ?? [])
    }

    private mutating func user(_ message: ClaudeLine.Message) -> [AgentEvent] {
        message.content.blocks.flatMap { block -> [AgentEvent] in
            switch block.type {
            case "tool_result":
                if let id = block.toolUseID, cardTools.remove(id) != nil { return [] }
                return toolFinished(block)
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
        let said = (line.localCommand == "compact" ? [.compactionEnded(compactionResult(line))] : []) + commandOutput
        commandOutput = []
        compactError = nil
        return said + ending(line, interrupted: interrupted)
    }

    /// The CLI refuses a compaction without calling the turn failed. With nothing to compact, its only
    /// sign is what it says.
    private func compactionResult(_ line: ClaudeLine) -> CompactionResult {
        let said = line.result.flatMap { $0.isEmpty ? nil : $0 }
        guard let reason = compactError ?? said else { return .done }
        return limitResetsAt.map { .limitReached(reason, resetsAt: $0) } ?? .failed(reason)
    }

    private mutating func ending(_ line: ClaudeLine, interrupted: Bool) -> [AgentEvent] {
        guard line.isError != true || interrupted else {
            let message = line.errors?.joined(separator: "\n") ?? line.result ?? line.subtype ?? "error"
            return [hitUsageLimit(line) ? .limitReached(message, resetsAt: limitResetsAt) : .turnFailed(message), .status(.idle)]
        }
        if !interrupted { limitResetsAt = nil }
        let turnCost = line.modelUsageSinceLastResult.map { $0.values.compactMap(\.costUSD).reduce(0, +) }
        return [
            .turnCompleted(TurnSummary(
                finalText: interrupted ? "" : line.result ?? "",
                inputTokens: line.usage?.totalInput,
                outputTokens: line.usage?.outputTokens,
                costUSD: turnCost ?? line.totalCostUSD,
                durationMs: line.durationMs,
                interrupted: interrupted,
                checkpoint: lastEntry)),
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
        let field = primaryField[tool]
        let value = if let field { input[field]?.string } else { headline(input) }
        guard let value else {
            return input == .object([:]) ? "" : truncated(input.compactText)
        }
        let firstLine = value.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? value
        if field?.hasSuffix("_path") == true, let cwd, firstLine.hasPrefix(cwd + "/") {
            return truncated(String(firstLine.dropFirst(cwd.count + 1)))
        }
        return truncated(firstLine)
    }

    private static let headlineFields = ["query", "prompt", "description", "name", "path", "url", "content", "text", "message"]

    /// The words that say most about a call to a tool with no primary field.
    private static func headline(_ input: JSONValue) -> String? {
        guard case .object(let fields) = input else { return nil }
        return (headlineFields + fields.keys.sorted()).lazy.compactMap { fields[$0]?.string }.first { !$0.isEmpty }
    }

    /// What an approval shows beyond its one line: all of an unlisted tool's input, since the line
    /// picks one field, or else the primary value when the line cuts it short.
    static func overflow(tool: String, input: JSONValue) -> String? {
        guard !isMCP(tool), let field = primaryField[tool] else { return fields(input) }
        let value = input[field]?.string ?? input.compactText
        return value.contains("\n") || value.count > maxLength ? value : nil
    }

    private static func line(_ call: BridgeTool, _ input: JSONValue) -> String {
        func joined(_ keys: String...) -> String { keys.compactMap { input[$0]?.string }.joined(separator: ": ") }
        return switch call {
        case .listAgents: ""
        case .sendMessage: joined("to", "text")
        case .readTranscript: joined("agent")
        case .openPane: joined("kind", "agent", "url")
        case .readyToCompact: joined("next")
        case .spawnAgent: joined("harness", "prompt")
        case .renameSession: joined("name")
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
