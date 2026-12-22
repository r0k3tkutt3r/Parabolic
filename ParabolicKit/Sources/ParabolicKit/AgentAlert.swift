import Foundation

/// Something an agent did that is worth interrupting the user for when they are looking elsewhere.
public struct AgentAlert: Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case finished, failed, approval }

    public let agentID: AgentID
    public let kind: Kind
    /// The agent's name.
    public let title: String
    /// The last path component of the agent's workspace folder.
    public let folder: String
    public let body: String

    static let maxBodyLength = 120

    /// nil for events that never alert. `pending` is what the agent waits on once the event is in.
    public init?(event: AgentEvent, agentID: AgentID, agentName: String, folder: String, pending: [PendingRequest] = []) {
        let kind: Kind
        let body: String
        switch event {
        case .turnCompleted(let summary) where summary.interrupted:
            kind = .failed
            body = "Stopped"
        case .turnCompleted(let summary):
            kind = .finished
            body = Self.status("Finished", Self.firstLine(of: summary.finalText))
        case .turnFailed(let message), .limitReached(let message, _):
            kind = .failed
            body = Self.status("Failed", Self.firstLine(of: message))
        case .approvalRequested(let approval):
            kind = .approval
            body = Self.status(PendingRequest.Kind.permission.title, Self.firstLine(of: approval.summary) ?? approval.tool)
        case .questionAsked(let question):
            kind = .approval
            body = Self.status(PendingRequest.Kind.question.title, question.items.first.flatMap { Self.firstLine(of: $0.prompt) })
        case .planProposed(let plan) where plan.reply == .request:
            kind = .approval
            body = Self.status(PendingRequest.Kind.plan.title, Self.firstLine(of: plan.text))
        default:
            return nil
        }
        self.agentID = agentID
        self.kind = kind
        self.title = agentName
        self.folder = folder
        // With several waiting, say the same as the sidebar does, which names the oldest.
        if kind == .approval, let first = pending.first, pending.count > 1 {
            self.body = AgentDisplayState.needs(first.kind, count: pending.count).label
        } else {
            self.body = Self.clamped(body)
        }
    }

    private static func status(_ label: String, _ detail: String?) -> String {
        detail.map { "\(label): \($0)" } ?? label
    }

    /// The first line with words in it, without the markdown that would show up as stray symbols.
    static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).lazy
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .map(plain).first { !$0.isEmpty }
    }

    private static func plain(_ line: Substring) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while let first = text.first, "#->".contains(first) || (first == "*" && text.dropFirst().first == " ") {
            text = text.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        return text.replacing("**", with: "").trimmingCharacters(in: .whitespaces)
    }

    private static func clamped(_ text: String) -> String {
        text.count <= maxBodyLength ? text : text.prefix(maxBodyLength - 1) + "…"
    }
}
