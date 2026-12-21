import Foundation

/// What taking a conversation back to one of the user's messages removes.
public struct RewindSummary: Equatable, Sendable {
    /// Messages the user sent after this one. They go too, with every reply.
    public let laterMessages: Int
    /// No earlier turn can be carried on from, so the agent starts over with no memory of the chat.
    public let startsOver: Bool
    /// Starting over loses messages that stay on screen.
    public let forgetsEarlier: Bool

    /// nil when `row` isn't a message of the user's.
    public init?(rewindingTo row: String, in items: [TranscriptItem]) {
        guard let index = items.firstIndex(where: { $0.id == row }), case .user = items[index] else { return nil }
        laterMessages = items[(index + 1)...].filter { if case .user = $0 { true } else { false } }.count
        let previous = items[..<index].reversed().lazy.compactMap { item -> TurnSummary? in
            if case .turnEnd(_, let summary) = item { summary } else { nil }
        }.first
        startsOver = previous?.checkpoint == nil
        forgetsEarlier = startsOver && items[..<index].contains { if case .user = $0 { true } else { false } }
    }

    /// Losing more than the last exchange, or moving a draft, is worth a question first.
    public func needsConfirmation(displacingDraft: Bool) -> Bool {
        laterMessages > 0 || forgetsEarlier || displacingDraft
    }

    /// What the confirmation says will happen.
    public func explanation(displacingDraft: Bool) -> String {
        let later = switch laterMessages {
        case 0: ""
        case 1: ", and 1 later message with its replies,"
        default: ", and \(laterMessages) later messages with their replies,"
        }
        var sentences = ["This message and its replies\(later) leave the conversation.", "Files on disk stay as they are."]
        if startsOver { sentences.append("The agent starts over with no memory of this chat.") }
        if displacingDraft { sentences.append("Your unsent draft is set aside, and you can restore it above the message box.") }
        return sentences.joined(separator: " ")
    }
}
