import SwiftUI
import ParabolicKit

/// How the question and plan cards reach `AgentSession`. Like `ApprovalResponder` it lives in the
/// environment so `TranscriptRow`'s `==` compares only the item, and equality is the session's identity.
struct CardResponder: Equatable {
    var key: AgentID?
    var answer: @MainActor (ApprovalID, QuestionAnswers?) -> Void = { _, _ in }
    var decide: @MainActor (String, PlanDecision) -> Void = { _, _ in }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
}

/// Takes the conversation back to before a user message. Which rows offer it follows `isEnabled`, so
/// a turn starting or ending redraws them; the closure's identity does not.
struct RewindAction: Equatable {
    var key: AgentID?
    var isEnabled = false
    var action: @MainActor (_ row: String, _ attachments: [Attachment]) -> Void = { _, _ in }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.isEnabled == rhs.isEnabled }
}

extension EnvironmentValues {
    @Entry var respondToCard = CardResponder()
    @Entry var rewind = RewindAction()
    /// The pane's own way into its composer; nil outside an agent's pane.
    @Entry var composerDraft: ComposerDraft?
}

/// What the rest of a pane can ask of its composer: take this text back, or take the keyboard.
/// One per pane, so a rewind or a plan card reaches only its own message box.
@MainActor @Observable
final class ComposerDraft {
    struct Restore: Equatable {
        let id = UUID()
        let text: String
        let attachments: [Attachment]
    }

    private(set) var restore: Restore?
    private(set) var focusRequests = 0

    func put(_ text: String, attachments: [Attachment] = []) {
        restore = Restore(text: text, attachments: attachments)
        focus()
    }

    func focus() { focusRequests += 1 }
}
