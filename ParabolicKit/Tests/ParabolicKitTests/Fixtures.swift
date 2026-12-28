import Foundation
@testable import ParabolicKit

enum Fixture {
    static let claudeDir = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../../Fixtures/claude")
        .standardized

    static func lines(_ name: String) throws -> [String] {
        let text = try String(contentsOf: claudeDir.appending(path: name), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    static func claudeEvents(_ name: String) throws -> [AgentEvent] {
        var parser = ClaudeEventParser()
        return try lines(name).flatMap { parser.parse(line: $0) }
    }
}

/// A one-line label per event, so a test can assert a readable sequence.
func label(_ event: AgentEvent) -> String {
    switch event {
    case .sessionStarted(let ref, let model): "session \(ref.id) \(model)"
    case .subagent(let subagent): "subagent \(subagent.title) \(subagent.model ?? "-") \(subagent.status)"
    case .userMessage(_, let text, let attachments): "user \(text)" + (attachments ?? []).map { " +\($0.url.lastPathComponent)" }.joined()
    case .assistantDelta(let id, _): "delta \(id)"
    case .assistantMessage(let id, let text): "message \(id) \(text)"
    case .reasoningDelta(let id, _): "reasoning \(id)"
    case .reasoningMessage(let id, let text): "reasoningMessage \(id) \(text)"
    case .toolStarted(let call): "tool \(call.id) \(call.name) \(call.summary)" + (call.parentID.map { " in \($0)" } ?? "")
    case .toolOutput(let id, _): "toolOutput \(id)"
    case .toolFinished(let id, let result): "toolFinished \(id) error=\(result.isError)"
    case .fileChange(_, let path, _): "fileChange \(path)"
    case .approvalRequested(let a): "approval \(a.id.raw) \(a.tool) \(a.summary)"
    case .approvalResolved(let id, let d): "approvalResolved \(id.raw) \(d?.rawValue ?? "expired")"
    case .turnCompleted(let s): "turnCompleted interrupted=\(s.interrupted) \(s.finalText)"
    case .turnFailed(let message): "turnFailed \(message)"
    case .limitReached(let m, let reset): "limitReached \(m) \(reset.map { "\(Int($0.timeIntervalSince1970))" } ?? "undated")"
    case .handedOff(let h): "handedOff \(h.to.rawValue)"
    case .status(let status): "status \(status.rawValue)"
    case .unknown(let type, _): "unknown \(type)"
    case .permissionMode(let mode, let reason): "permissionMode \(mode.rawValue) \(reason ?? "")"
    case .notice(let text): "notice \(text)"
    case .toldAgent(let text): "told \(text)"
    case .compaction(let c): "compaction \(c.title)"
    case .compactionEnded(let result): "compactionEnded \(result)"
    case .left(let kind, let model): "left \(kind.rawValue) \(model)"
    case .cleared: "cleared"
    case .fastMode(let status): "fastMode on=\(status.isOn) \(status.unavailableReason ?? "")"
    case .questionAsked(let q): "question \(q.id.raw) " + q.items.map { "\($0.prompt) [\($0.options.map(\.label).joined(separator: "|"))]" }.joined(separator: "; ")
    case .questionResolved(let id, let answers): "questionResolved \(id.raw) \(answers.map { "\($0)" } ?? "declined")"
    case .planProposed(let plan): "plan \(plan.id) \(plan.reply)"
    case .planResolved(let id, let decision): "planResolved \(id) \(decision?.rawValue ?? "expired")"
    case .todos(let items): "todos " + items.map { "\($0.id):\($0.title):\($0.status.rawValue)" }.joined(separator: ", ")
    case .contextUsage(let usage): "context \(usage.usedTokens)/\(usage.windowTokens.map(String.init) ?? "?")"
    case .rateLimits(let windows): "rateLimits " + windows.map { "\($0.name)=\($0.utilization)" }.joined(separator: " ")
    case .rewound(let item): "rewound \(item)"
    }
}

/// Streaming deltas, and the readings of meters (context, usage limits) that arrive between rows;
/// assertions about a turn's sequence of rows skip them.
func isIncidental(_ event: AgentEvent) -> Bool {
    switch event {
    case .assistantDelta, .reasoningDelta, .contextUsage, .rateLimits: true
    default: false
    }
}
