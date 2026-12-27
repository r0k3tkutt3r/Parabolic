import Foundation

/// Turns the notifications and server requests of one Codex agent into AgentEvents. A pure value:
/// feed it the lines of the agent's thread and its subagents' in order, it returns the events each
/// line produces.
struct CodexEventParser: Sendable {
    /// Thread-scoped noise seen in captures. Status changes are re-derived from turn and approval
    /// events; the turn diff repeats what each file change item carries.
    static let ignoredMethods: Set<String> = [
        "thread/started", "thread/status/changed", "thread/goal/cleared", "mcpServer/startupStatus/updated",
        "hook/started", "hook/completed", "turn/diff/updated",
        // About the user's Codex setup (hook timeouts, too many skills), repeated on every thread.
        "warning",
        // The reviewer's verdict arrives on item/autoApprovalReview/completed; this repeats it in prose.
        "item/autoApprovalReview/started", "guardianWarning",
        // The plan shows once whole; the mode and the name are what Parabolic asked for.
        "item/plan/delta", "thread/settings/updated", "thread/name/updated",
        "turn/moderationMetadata", "thread/readState/changed",
        // Input typed into a running command, whose own step covers it.
        "item/commandExecution/terminalInteraction",
    ]

    /// A request Codex is waiting on, and how its answer is worded.
    struct PendingApproval: Equatable {
        enum Form: Equatable {
            /// `host` when the question is about a network connection the command wants.
            case command(host: String? = nil)
            /// `root` when Codex asks to write anywhere under a folder.
            case fileChange(root: String? = nil)
            /// The tool's qualified name.
            case elicitation(tool: String)
            /// Questions for the user rather than a decision.
            case question

            /// What `allowForSession` does for this request, which `CodexHarness.respond` carries out.
            var grant: Grant? {
                switch self {
                case .command(let host): Grant([host.map(Grant.Scope.host) ?? .sameCommand], lasts: .codexSession)
                case .fileChange(let root): Grant([root.map(Grant.Scope.folder) ?? .sameFiles], lasts: .codexSession)
                case .elicitation(let tool): Grant([.tool(ToolSummary.mcpTitle(tool) ?? tool)])
                case .question: nil
                }
            }
        }
        let request: RPCID
        let form: Form

        func lapse(_ id: ApprovalID) -> AgentEvent {
            form == .question ? .questionResolved(id: id, answers: nil) : .approvalResolved(id: id, decision: nil)
        }
    }

    /// A subagent, whose thread reads like any other.
    private struct Child {
        var subagent: Subagent
        var parser: CodexEventParser
        /// The call that gave this child its current work and receives its answer.
        var answerCard: String
        /// The call whose answer has come.
        var answered: String?

        /// Ends the work under way, with what its call shows for it.
        mutating func finish(_ status: Subagent.Status, _ output: String) -> [AgentEvent] {
            answered = answerCard
            return become(status) + [.toolFinished(id: answerCard, result: ToolResult(output: output, isError: status == .failed))]
        }

        mutating func become(_ status: Subagent.Status) -> [AgentEvent] {
            guard status != subagent.status else { return [] }
            subagent.status = status
            return [.subagent(subagent)]
        }
    }

    private struct Turn {
        let id: String
        let usageBefore: TokenUsageNotification.Usage.Breakdown?
        var finalText = ""
        var failure: TurnError?
    }

    private let folder: String?
    private var turn: Turn?
    private var usage: TokenUsageNotification.Usage.Breakdown?
    /// Tool items by id, so an approval request (which names only the item) can describe it.
    private var items: [String: ThreadItem] = [:]
    /// Approval requests asked and not yet resolved.
    private var approvals: [ApprovalID: PendingApproval] = [:]
    private var answered: Set<RPCID> = []
    /// The card of the review under way. Codex enters review mode before its turn starts.
    private var review: String?
    private var goal: GoalNotification.Goal?
    /// The agent's own thread, which a subagent's message to it names.
    private var thread: String?
    /// Every subagent by its thread, however deep: only the agent's own parser has any.
    private var children: [String: Child] = [:]

    init(folder: String? = nil) {
        self.folder = folder
    }

    var activeTurnID: String? { turn?.id }

    /// Whether a request became an approval the user can answer.
    func isPending(_ request: RPCID) -> Bool {
        approvals.values.contains { $0.request == request } || children.values.contains { $0.parser.isPending(request) }
    }

    /// The subagents' threads, each with the turn it is in.
    var subagentThreads: [(String, String?)] { children.map { ($0.key, $0.value.parser.activeTurnID) } }

    private mutating func closeRequests(reportLapses: Bool) -> [AgentEvent] {
        let lapsed = reportLapses ? approvals.compactMap { id, pending in
            answered.contains(pending.request) ? nil : pending.lapse(id)
        } : []
        approvals.removeAll()
        answered.removeAll()
        return lapsed
    }

    /// What to answer, or nil when the request is no longer pending.
    mutating func answer(_ approval: ApprovalID) -> PendingApproval? {
        guard let pending = approvals[approval] else {
            guard let thread = children.first(where: { $0.value.parser.approvals[approval] != nil })?.key else { return nil }
            return children[thread]?.parser.answer(approval)
        }
        answered.insert(pending.request)
        return pending
    }

    mutating func parse(_ line: CodexLine) -> [AgentEvent] {
        if thread == nil { thread = line.threadID }
        let caller = line.threadID.flatMap { children[$0]?.subagent.id }
        var events = if caller != nil, let thread = line.threadID { subagent(thread, line) } else { read(line) }
        // A quick subagent answers before the call that started it returns, whose own result is empty.
        if let item = line.item, children.values.contains(where: { $0.answered == item.id }) {
            events.removeAll { if case .toolFinished(item.id, _) = $0 { true } else { false } }
        }
        return events + started(by: line.item, caller: caller)
    }

    private mutating func started(by item: ThreadItem?, caller: String?) -> [AgentEvent] {
        guard let item else { return [] }
        var events: [AgentEvent] = []
        for childThread in item.workingThreads where childThread != thread {
            if children[childThread] != nil {
                children[childThread]?.answerCard = item.id
                continue
            }
            let subagent = Subagent(id: item.id, parentID: caller, title: Self.title(item),
                                    model: item.model.flatMap { $0.isEmpty ? nil : $0 }, thread: childThread)
            children[childThread] = Child(subagent: subagent, parser: CodexEventParser(folder: folder), answerCard: item.id)
            events.append(.subagent(subagent))
        }
        return events
    }

    /// A subagent's own words stay inside it, apart from its answer; its tool calls nest under the
    /// call that started it. Its turns alone say how it is doing: one of the two ways Codex runs
    /// subagents reports no failure anywhere else.
    private mutating func subagent(_ thread: String, _ line: CodexLine) -> [AgentEvent] {
        guard var child = children[thread] else { return [] }
        let card = child.subagent.id
        var events: [AgentEvent] = []
        // Its turn/started can be lost before the thread is claimed. Without a turn, Stop couldn't reach it.
        if case .request = line.kind, child.parser.turn == nil, let turn = line.params(TurnScope.self)?.turnId {
            child.parser.turn = Turn(id: turn, usageBefore: child.parser.usage)
            events += child.become(.running)
        }
        for event in child.parser.read(line, subagent: card) {
            switch event {
            case .status(.working):
                events += child.become(.running)
            case .turnCompleted(let turn):
                events += turn.interrupted ? child.become(.stopped) : child.finish(.completed, turn.finalText)
            case .turnFailed(let reason), .limitReached(let reason, _):
                events += child.finish(.failed, reason)
            case .toolStarted(let call):
                events.append(.toolStarted(ToolCall(id: call.id, name: call.name, inputJSON: call.inputJSON,
                                                    summary: call.summary, parentID: card)))
            case .toolOutput, .toolFinished, .fileChange, .approvalRequested, .approvalResolved,
                 .questionAsked, .questionResolved, .notice, .unknown:
                events.append(event)
            default:
                break
            }
        }
        children[thread] = child
        return events
    }

    /// The events of a line of this parser's own thread.
    private mutating func read(_ line: CodexLine, subagent: String? = nil) -> [AgentEvent] {
        guard let method = line.method else { return [] }
        if case .request(let id, _) = line.kind {
            return request(id, method: method, line, subagent: subagent) ?? [.unknown(type: method, raw: line.raw)]
        }
        if Self.ignoredMethods.contains(method) { return [] }
        return notification(method, line, reportLapses: subagent != nil) ?? [.unknown(type: method, raw: line.raw)]
    }

    /// nil when the line isn't one this parser understands.
    private mutating func notification(_ method: String, _ line: CodexLine, reportLapses: Bool) -> [AgentEvent]? {
        switch method {
        case "turn/started":
            guard let p = line.params(TurnNotification.self) else { return nil }
            turn = Turn(id: p.turn.id, usageBefore: usage)
            return [.status(.working)]
        case "turn/completed":
            guard let p = line.params(TurnNotification.self) else { return nil }
            let lapsed = closeRequests(reportLapses: reportLapses)
            return lapsed + completed(p.turn)
        case "thread/tokenUsage/updated":
            guard let p = line.params(TokenUsageNotification.self) else { return nil }
            usage = p.tokenUsage.total
            guard let used = p.tokenUsage.last?.totalTokens else { return [] }
            return [.contextUsage(ContextUsage(usedTokens: used, windowTokens: p.tokenUsage.modelContextWindow))]
        case "error":
            guard let p = line.params(ErrorNotification.self) else { return nil }
            if p.willRetry { return [] }
            guard turn != nil else {
                let lapsed = closeRequests(reportLapses: reportLapses)
                return lapsed + [Self.failed(p.error)]
            }
            turn?.failure = p.error
            return []
        case "thread/goal/updated":
            guard let p = line.params(GoalNotification.self) else { return nil }
            return goalUpdated(p.goal)
        case "item/agentMessage/delta":
            guard let p = line.params(DeltaNotification.self) else { return nil }
            return [.assistantDelta(id: p.itemId, text: p.delta)]
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard let p = line.params(DeltaNotification.self) else { return nil }
            return [.reasoningDelta(id: p.itemId, text: p.delta)]
        case "item/commandExecution/outputDelta", "item/fileChange/outputDelta":
            guard let p = line.params(DeltaNotification.self) else { return nil }
            return [.toolOutput(id: p.itemId, chunk: p.delta)]
        case "item/started":
            guard let p = line.params(ItemNotification.self) else { return nil }
            return started(p.item)
        case "item/completed":
            guard let p = line.params(ItemNotification.self) else { return nil }
            return finished(p.item, raw: line.raw)
        case "item/autoApprovalReview/completed":
            guard let p = line.params(AutoReviewNotification.self) else { return nil }
            return Self.refusal(p).map { [.notice($0)] } ?? []
        case "serverRequest/resolved":
            guard let p = line.params(ServerRequestResolved.self) else { return nil }
            guard let (approval, pending) = approvals.first(where: { $0.value.request == p.requestId }).map({ ($0.key, $0.value) })
            else { return [] }
            approvals[approval] = nil
            guard answered.remove(p.requestId) == nil else { return [] }
            return [pending.lapse(approval)]
        default:
            return nil
        }
    }

    private mutating func completed(_ ended: TurnNotification.Turn) -> [AgentEvent] {
        let open = turn
        turn = nil
        review = nil
        items.removeAll()
        if ended.status == "failed" {
            return [Self.failed(ended.error ?? open?.failure), .status(.idle)]
        }
        let input = usage.map { $0.inputTokens - (open?.usageBefore?.inputTokens ?? 0) }
        let output = usage.map { $0.outputTokens - (open?.usageBefore?.outputTokens ?? 0) }
        let summary = TurnSummary(finalText: open?.finalText ?? "", inputTokens: input, outputTokens: output,
                                  durationMs: ended.durationMs, interrupted: ended.status == "interrupted",
                                  checkpoint: ended.id)
        return [.turnCompleted(summary), .status(.idle)]
    }

    /// Codex reports the goal again whenever its token count moves; only a new goal or status is news.
    private mutating func goalUpdated(_ updated: GoalNotification.Goal) -> [AgentEvent] {
        guard updated != goal else { return [] }
        goal = updated
        // Named by the goal itself, so one reported again after a relaunch finds its row.
        let id = "goal-\(updated.threadId)-\(updated.createdAt)-\(updated.status)"
        let input = JSONValue.object(["objective": .string(updated.objective), "status": .string(updated.status)])
        return [.toolStarted(ToolCall(id: id, name: "Goal", inputJSON: input.compactText, summary: Self.oneLine(updated.objective))),
                .toolFinished(id: id, result: ToolResult(output: "\(updated.objective)\n\(updated.status)", isError: false))]
    }

    private mutating func started(_ item: ThreadItem) -> [AgentEvent] {
        guard let call = toolCall(item) else { return [] }
        if item.type == "enteredReviewMode" { review = item.id }
        items[item.id] = item
        return [.toolStarted(call)]
    }

    private mutating func finished(_ item: ThreadItem, raw: String) -> [AgentEvent] {
        switch item.type {
        case "userMessage":
            // AgentSession records the user's own words when it sends them.
            return []
        case "agentMessage":
            let text = item.text ?? ""
            turn?.finalText = text
            return [.assistantMessage(id: item.id, text: text)]
        case "reasoning":
            let summary = (item.summary ?? []).joined(separator: "\n\n")
            let text = summary.isEmpty ? (item.content ?? []).joined(separator: "\n\n") : summary
            return text.isEmpty ? [] : [.reasoningMessage(id: item.id, text: text)]
        case "commandExecution":
            let declined = item.status == "declined"
            let output = item.aggregatedOutput ?? (declined ? "Declined." : "")
            let failed = item.status != "completed" || (item.exitCode ?? 0) != 0
            return [.toolFinished(id: item.id, result: ToolResult(output: output, isError: failed))]
        case "fileChange":
            let changes = item.changes ?? []
            let applied = item.status == "completed"
            let output = item.status == "declined" ? "Declined."
                : changes.map { "\($0.kind?.type ?? "update") \(relative($0.path))" }.joined(separator: "\n")
            return (applied ? changes.map { .fileChange(id: item.id, path: $0.path, diff: $0.diff) } : [])
                + [.toolFinished(id: item.id, result: ToolResult(output: output, isError: !applied))]
        case "mcpToolCall":
            let output = (item.result?.content ?? [])
                // An image is megabytes of base64.
                .map { $0["text"]?.string ?? "[\($0["type"]?.string ?? "data")]" }.joined(separator: "\n")
            return [.toolFinished(id: item.id, result: ToolResult(output: item.error?.message ?? output,
                                                                  isError: item.status != "completed"))]
        case "enteredReviewMode":
            return []
        case "exitedReviewMode":
            // The findings follow as an ordinary agent message.
            guard let id = review else { return [] }
            review = nil
            return [.toolFinished(id: id, result: ToolResult(output: item.review ?? "", isError: false))]
        case "contextCompaction":
            return [.toolFinished(id: item.id, result: ToolResult(output: "", isError: false))]
        case "plan":
            // Codex proposes the plan as its turn ends; carrying it out is a turn out of plan mode.
            return [.planProposed(ProposedPlan(id: item.id, text: item.text ?? "", reply: .message(Self.implementPlan)))]
        case "imageView", "webSearch":
            // Codex may skip `item/started`, and a search's words arrive only now.
            return started(item) + [.toolFinished(id: item.id, result: ToolResult(output: "", isError: false))]
        case "collabAgentToolCall", "subAgentActivity":
            // Waiting for a subagent, or stopping it, shows on the subagent itself.
            guard item.givesWork else { return [] }
            // It has begun; its answer follows when its own turn ends.
            let refused = item.status != nil && item.status != "completed"
            return started(item) + [.toolFinished(id: item.id, result: ToolResult(output: "", isError: refused))]
        default:
            return [.unknown(type: "item/\(item.type)", raw: raw)]
        }
    }

    /// The card for an item that runs something; nil for messages, reasoning, and unknown types.
    private func toolCall(_ item: ThreadItem) -> ToolCall? {
        switch item.type {
        case "commandExecution":
            let kinds = (item.commandActions ?? []).compactMap(\.type)
            let reads = (item.commandActions ?? []).filter { $0.type == "read" }.compactMap(\.path).map(relative)
            let input = JSONValue.object(["command": .string(item.command ?? ""), "cwd": .string(item.cwd ?? ""),
                                          "actions": .array(kinds.map(JSONValue.string)),
                                          "reads": .array(reads.map(JSONValue.string))])
            return ToolCall(id: item.id, name: "Shell", inputJSON: input.compactText,
                            summary: Self.commandSummary(item.command, actions: item.commandActions))
        case "fileChange":
            let changes = item.changes ?? []
            let input = JSONValue.array(changes.map { change in
                .object(["path": .string(change.path), "kind": .string(change.kind?.type ?? "update"),
                         "diff": .string(change.diff ?? "")])
            })
            let paths = changes.map { relative($0.path) }
            let summary = paths.count > 1 ? "\(paths[0]) and \(paths.count - 1) more" : paths.first ?? ""
            return ToolCall(id: item.id, name: "Edit", inputJSON: input.compactText, summary: Self.oneLine(summary))
        case "mcpToolCall":
            let name = BridgeTool.qualifiedName(server: item.server ?? "", tool: item.tool ?? "")
            let input = item.arguments ?? .object([:])
            return ToolCall(id: item.id, name: name, inputJSON: input.compactText,
                            summary: ToolSummary.line(tool: name, input: input, cwd: folder))
        case "imageView":
            let path = item.path ?? ""
            return ToolCall(id: item.id, name: "View Image", inputJSON: JSONValue.object(["path": .string(path)]).compactText,
                            summary: Self.oneLine(relative(path)))
        case "webSearch":
            let opened = item.action?.type == "openPage" ? item.action?.url : nil
            let query = item.query ?? ""
            let input = JSONValue.object(opened.map { ["url": .string($0)] } ?? ["query": .string(query)])
            return ToolCall(id: item.id, name: "WebSearch", inputJSON: input.compactText, summary: Self.oneLine(opened ?? query))
        case "contextCompaction":
            return ToolCall(id: item.id, name: "Compact", inputJSON: "{}", summary: "Compacting the conversation")
        case "enteredReviewMode":
            return ToolCall(id: item.id, name: "Review", inputJSON: "{}", summary: Self.oneLine(item.review ?? ""))
        case "collabAgentToolCall", "subAgentActivity":
            guard item.givesWork else { return nil }
            let input = JSONValue.object(["prompt": item.prompt, "model": item.model].compactMapValues { $0.map(JSONValue.string) })
            return ToolCall(id: item.id, name: "Agent", inputJSON: input.compactText, summary: Self.title(item))
        default:
            return nil
        }
    }

    /// nil for an approval, which needs no words: the command just runs.
    private static func refusal(_ p: AutoReviewNotification) -> String? {
        let verdict: String
        switch p.review.status {
        case "denied": verdict = "denied"
        case "timedOut": verdict = "ran out of time on"
        case "aborted": verdict = "didn't finish judging"
        default: return nil
        }
        let what = p.action?.command.map { oneLine(unwrapShell($0)) } ?? p.action?.toolName ?? "an action"
        return ["Codex's reviewer \(verdict): \(what)", p.review.rationale].compactMap(\.self).joined(separator: "\n")
    }

    static let implementPlan = "Implement the plan."

    private mutating func request(_ id: RPCID, method: String, _ line: CodexLine, subagent: String?) -> [AgentEvent]? {
        if method == "item/tool/requestUserInput" {
            guard let p = line.params(UserInputRequest.self) else { return nil }
            // Request ids start over with each server, so the turn keeps this one unique in the log.
            let question = Question(id: ApprovalID("\(p.turnId)-input-\(id)"), items: p.questions.map { q in
                let options = (q.options ?? []).map { Question.Option(label: $0.label, detail: $0.description ?? "") }
                return Question.Item(id: q.id, header: q.header ?? "", prompt: q.question, options: options,
                                     allowsOther: q.isOther == true || options.isEmpty)
            }, subagent: subagent)
            approvals[question.id] = PendingApproval(request: id, form: .question)
            return [.questionAsked(question)]
        }
        var approval: Approval
        let form: PendingApproval.Form
        switch method {
        case "item/commandExecution/requestApproval":
            guard let p = line.params(CommandApprovalRequest.self) else { return nil }
            let host = p.networkApprovalContext?.host
            let typed = Self.commandSummary(p.command, actions: p.commandActions)
            let summary = typed.isEmpty ? host.map { "Connect to \($0)" } ?? typed : typed
            let command = p.command.map(Self.unwrapShell)
            approval = Approval(id: ApprovalID(p.approvalId ?? p.itemId), tool: "Shell", summary: summary,
                                detail: command == summary ? nil : command,
                                note: p.reason ?? host.map { "Needs network access to \($0)" },
                                // Refusing the network, or one part of a command, leaves the rest of it to run.
                                call: host == nil && p.approvalId == nil ? p.itemId : nil)
            form = .command(host: host)
        case "item/fileChange/requestApproval":
            guard let p = line.params(FileChangeApprovalRequest.self) else { return nil }
            let item = items[p.itemId]
            let diffs = (item?.changes ?? []).map { "\(relative($0.path))\n\($0.diff ?? "")" }
            let detail = diffs.joined(separator: "\n\n")
            approval = Approval(id: ApprovalID(p.itemId), tool: "Edit",
                                summary: item.flatMap(toolCall)?.summary ?? "Change files",
                                detail: detail.isEmpty ? nil : detail, note: p.reason, call: p.itemId)
            form = .fileChange(root: p.grantRoot)
        case "mcpServer/elicitation/request":
            guard let p = line.params(ElicitationRequest.self), let tool = p.approvedTool else { return nil }
            let input = p.meta?.toolParams ?? .object([:])
            // Request ids start over with each server, so the turn keeps this one unique in the log.
            approval = Approval(id: ApprovalID("\(p.turnId ?? "")-elicitation-\(id)"), tool: ToolSummary.mcpTitle(tool) ?? tool,
                                summary: ToolSummary.line(tool: tool, input: input, cwd: folder),
                                detail: ToolSummary.overflow(tool: tool, input: input))
            form = .elicitation(tool: tool)
        default:
            return nil
        }
        approval.grant = form.grant
        approval.subagent = subagent
        approvals[approval.id] = PendingApproval(request: id, form: form)
        return [.approvalRequested(approval)]
    }

    /// A subagent's own name if it has one, or else what it was asked.
    private static func title(_ item: ThreadItem) -> String {
        item.agentPath?.split(separator: "/").last.map { String($0).replacing("_", with: " ") } ?? oneLine(item.prompt ?? "")
    }

    private func relative(_ path: String) -> String {
        guard let folder, path.hasPrefix(folder + "/") else { return path }
        return String(path.dropFirst(folder.count + 1))
    }

    /// The command as typed: Codex reports it wrapped in the login shell that runs it.
    static func commandSummary(_ command: String?, actions: [ThreadItem.CommandAction]?) -> String {
        if let actions, actions.count == 1, let typed = actions[0].command { return oneLine(typed) }
        return oneLine(command.map(unwrapShell) ?? "")
    }

    static func unwrapShell(_ command: String) -> String {
        let wrapped = /^(?:\S*\/)?(?:ba|z)?sh -l?c (['"])(.*)\1$/.dotMatchesNewlines()
        return (try? wrapped.wholeMatch(in: command)).map { String($0.output.2) } ?? command
    }

    private static let maxSummary = 120

    static func oneLine(_ text: String) -> String {
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? text
        return first.count <= maxSummary ? first : first.prefix(maxSummary - 1) + "…"
    }

    private static func failed(_ error: TurnError?) -> AgentEvent {
        guard let error else { return .turnFailed("Codex couldn't finish this turn.") }
        let reason = [error.message, error.additionalDetails].compactMap(\.self).joined(separator: "\n")
        return error.isUsageLimit ? .limitReached(reason) : .turnFailed(reason)
    }
}
