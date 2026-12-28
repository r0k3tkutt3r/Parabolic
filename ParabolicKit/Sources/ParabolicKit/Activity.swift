import Foundation

/// What a running tool is doing, independent of which harness named it.
public enum ToolActivity: Hashable, Sendable {
    case reading, searching, browsing, editing, running, delegating, planning, compacting, other
}

/// What the agent is doing right now, for indicators that should say more than "working".
public enum AgentActivity: Hashable, Sendable {
    case thinking, reasoning, writing, tool(ToolActivity), awaitingApproval
}

extension AgentActivity {
    /// The words for this activity: the turn's verb when there is one, except that waiting on the user stays plain.
    public func label(verb: String?) -> String {
        guard let verb, self != .awaitingApproval else { return label }
        return verb
    }

    public var label: String {
        switch self {
        case .thinking: "Thinking"
        case .reasoning: "Reasoning"
        case .writing: "Writing"
        case .awaitingApproval: "Waiting for you"
        case .tool(.reading): "Reading a file"
        case .tool(.searching): "Searching files"
        case .tool(.browsing): "Searching the web"
        case .tool(.editing): "Editing a file"
        case .tool(.running): "Running a command"
        case .tool(.delegating): "Running a subagent"
        case .tool(.planning): "Planning"
        case .tool(.compacting): "Compacting"
        case .tool(.other): "Using a tool"
        }
    }
}

extension ToolCall {
    public var activity: ToolActivity {
        switch name.lowercased() {
        case "read", "notebookread": .reading
        case "grep", "glob", "ls", "toolsearch": .searching
        case "websearch", "webfetch": .browsing
        case "edit", "multiedit", "write", "notebookedit": .editing
        case "bash", "bashoutput", "shell": commandActivity
        case "task", "agent": .delegating
        case "todowrite", "taskcreate", "taskupdate", "tasklist", "taskget", "goal", "exitplanmode": .planning
        case "compact": .compacting
        case BridgeTool.spawnAgent.qualifiedName: .delegating
        default: .other
        }
    }

    var input: JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(inputJSON.utf8)) }

    /// Codex tags each shell command with what it does; a command that only reads or searches is that, not "running".
    private var commandActivity: ToolActivity {
        guard case .array(let actions)? = input?["actions"] else { return .running }
        let kinds = actions.compactMap(\.string)
        guard !kinds.isEmpty, kinds.count == actions.count else { return .running }
        if kinds.allSatisfy({ $0 == "read" }) { return .reading }
        if kinds.allSatisfy({ $0 == "search" || $0 == "listFiles" }) { return .searching }
        return .running
    }
}

extension ToolCard {
    /// A call that only keeps the agent's own list. A proposed plan isn't one: the user has to see it.
    public var isBookkeeping: Bool { activity == .planning && call.name.lowercased() != "exitplanmode" }

    /// The output is a command's, even when all the command did was search.
    public var isShell: Bool { ["bash", "bashoutput", "shell"].contains(call.name.lowercased()) }
}

extension Transcript {
    /// nil unless a turn is in flight. The last live row says what is happening; with none, the model is thinking.
    public var activity: AgentActivity? {
        switch status {
        case .awaitingApproval: return .awaitingApproval
        case .working: break
        default: return nil
        }
        for item in items.reversed() {
            switch item {
            case .assistant(_, _, true): return .writing
            case .reasoning(_, _, true): return .reasoning
            case .tool(let card) where card.isRunning: return .tool(card.activity)
            case .compaction(let compaction) where compaction.outcome == .running: return .tool(.compacting)
            default: continue
            }
        }
        return .thinking
    }
}
