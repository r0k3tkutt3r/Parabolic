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
    /// The unsent input of the pane's agent: its message box and the question cards over it.
    @Entry var composerDraft: DraftBox?
}
