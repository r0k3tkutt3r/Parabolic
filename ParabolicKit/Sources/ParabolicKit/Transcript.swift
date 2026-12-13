import Foundation

/// One rendered row. `id` is stable for the row's lifetime so a lazy list keyed by it
/// re-lays out only the row a delta touched.
public enum TranscriptItem: Identifiable, Hashable, Sendable {
    case user(id: String, text: String)
    case assistant(id: String, text: String, isStreaming: Bool)
    case reasoning(id: String, text: String, isStreaming: Bool)
    case tool(ToolCard)
    case turnEnd(id: String, summary: TurnSummary)
    case failure(id: String, message: String)
    case unknown(id: String, type: String, raw: String)

    public var id: String {
        switch self {
        case .user(let id, _), .assistant(let id, _, _), .reasoning(let id, _, _),
             .turnEnd(let id, _), .failure(let id, _), .unknown(let id, _, _): id
        case .tool(let card): card.call.id
        }
    }
}

public struct ToolCard: Hashable, Sendable {
    public var call: ToolCall
    public var output: String
    public var result: ToolResult?
    public var isRunning: Bool { result == nil }
    public init(call: ToolCall, output: String = "", result: ToolResult? = nil) {
        self.call = call; self.output = output; self.result = result
    }
}

/// Folds AgentEvents into rows. Pure: the same events always give the same rows.
public struct Transcript: Sendable {
    public private(set) var items: [TranscriptItem] = []
    public private(set) var status: AgentStatus = .idle
    public init() {}
    public init(replaying events: some Sequence<AgentEvent>) {
        for e in events { apply(e) }
    }
    public mutating func apply(_ event: AgentEvent) {
        fatalError("implemented in M1 kit work")
    }
}
