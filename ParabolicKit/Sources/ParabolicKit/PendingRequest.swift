import Foundation

/// Something an agent can't go on without: what it waits for the user to decide.
public struct PendingRequest: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case permission, question, plan }

    /// The transcript row that shows it.
    public let id: String
    public let kind: Kind
    var subagent: String? = nil
}

extension Transcript {
    /// Every request still holding the turn, oldest first.
    public var pendingRequests: [PendingRequest] { items.pendingRequests }

    var subagentRequests: [String: [PendingRequest]] {
        guard status == .awaitingApproval else { return [:] }
        var requests: [String: [PendingRequest]] = [:]
        for request in pendingRequests {
            if let call = request.subagent { requests[subagentID(call), default: []].append(request) }
        }
        return requests
    }

    var hasRunningSubagent: Bool { subagents.contains { $0.status == .running } }

    var hasWorkingSubagent: Bool {
        guard hasRunningSubagent else { return false }
        let waiting = subagentRequests
        return subagents.contains { $0.status == .running && waiting[$0.id] == nil }
    }
}

extension [TranscriptItem] {
    public var pendingRequests: [PendingRequest] {
        compactMap { item in
            switch item {
            case .approval(let card) where card.state == .pending: PendingRequest(id: item.id, kind: .permission, subagent: card.approval.subagent)
            case .question(let card) where card.state == .pending: PendingRequest(id: item.id, kind: .question, subagent: card.question.subagent)
            case .plan(let card) where card.holdsTurn: PendingRequest(id: item.id, kind: .plan)
            default: nil
            }
        }
    }
}

/// Asks an agent's pane to scroll one row into view. Asking for the same row twice is two requests.
public struct RowReveal: Hashable, Sendable {
    public let row: String
    private let id = UUID()
}

extension AgentSession {
    /// Shows the row without deciding anything or moving the keyboard.
    public func reveal(row: String) {
        rowReveal = RowReveal(row: row)
        hasNewReveal = true
    }

    /// The row to scroll to, for a transcript on screen or one just made. Each is given out once, but a request
    /// still waiting every time.
    public func takeReveal() -> RowReveal? {
        defer { hasNewReveal = false }
        guard let rowReveal else { return nil }
        return hasNewReveal || transcript.pendingRequests.contains { $0.id == rowReveal.row } ? rowReveal : nil
    }
}
