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
    case .userMessage(_, let text): "user \(text)"
    case .assistantDelta(let id, _): "delta \(id)"
    case .assistantMessage(let id, let text): "message \(id) \(text)"
    case .reasoningDelta(let id, _): "reasoning \(id)"
    case .reasoningMessage(let id, let text): "reasoningMessage \(id) \(text)"
    case .toolStarted(let call): "tool \(call.id) \(call.name) \(call.summary)"
    case .toolOutput(let id, _): "toolOutput \(id)"
    case .toolFinished(let id, let result): "toolFinished \(id) error=\(result.isError)"
    case .fileChange(_, let path, _): "fileChange \(path)"
    case .approvalRequested(let a): "approval \(a.id.raw) \(a.tool) \(a.summary)"
    case .approvalResolved(let id, let d): "approvalResolved \(id.raw) \(d?.rawValue ?? "expired")"
    case .turnCompleted(let s): "turnCompleted interrupted=\(s.interrupted) \(s.finalText)"
    case .turnFailed(let message): "turnFailed \(message)"
    case .status(let status): "status \(status.rawValue)"
    case .unknown(let type, _): "unknown \(type)"
    case .permissionMode(let mode, let reason): "permissionMode \(mode.rawValue) \(reason ?? "")"
    case .notice(let text): "notice \(text)"
    case .cleared: "cleared"
    case .fastMode(let status): "fastMode on=\(status.isOn) \(status.unavailableReason ?? "")"
    }
}

func isDelta(_ event: AgentEvent) -> Bool {
    switch event {
    case .assistantDelta, .reasoningDelta: true
    default: false
    }
}
