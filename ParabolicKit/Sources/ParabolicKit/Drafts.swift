import Foundation
import Observation

/// Asks the message box to put its caret at an offset. Asking twice for the same offset is two requests.
public struct CaretRequest: Equatable, Sendable {
    public let id = UUID()
    public let offset: Int
    public init(offset: Int) { self.offset = offset }
}

/// The text and attachments of a message not yet sent.
public struct DraftInput: Equatable, Sendable {
    public var text: String
    public var attachments: [Attachment]
    public init(text: String = "", attachments: [Attachment] = []) { self.text = text; self.attachments = attachments }

    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) && attachments.isEmpty }
}

/// Picks and typed text in a question card that hasn't been submitted.
public struct QuestionDraft: Equatable, Sendable {
    public var picked: [String: Set<String>] = [:]
    public var otherIsOn: Set<String> = []
    public var otherText: [String: String] = [:]
    public init() {}
}

/// What a new chat has picked but not yet sent with. nil, or false, means not picked.
public struct NewChatPicks: Equatable, Sendable {
    public private(set) var folder: URL?
    /// The picked project, once it went away: while something is typed, no other stands in for it.
    public private(set) var lostFolder: URL?
    public var harness: HarnessKind?
    public var model: String?
    public var effort: String?
    public var fastMode = false
    public var mode: PermissionMode?

    public init() {}

    public static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public mutating func choose(_ folder: URL) {
        self.folder = folder
        lostFolder = nil
    }

    /// The choices that belong to one harness go with it.
    public mutating func switchHarness(to harness: HarnessKind) {
        self.harness = harness
        model = nil
        effort = nil
        fastMode = false
        mode = nil
    }

    /// Drops a project that is gone and fills an open choice only before the user starts a draft.
    public mutating func settle(fallbacks: [URL?], hasDraft: Bool, exists: (URL) -> Bool = isFolder) {
        if let folder, !exists(folder) {
            lostFolder = folder
            self.folder = nil
        }
        guard folder == nil, !hasDraft else { return }
        if let fallback = fallbacks.lazy.compactMap({ $0 }).first(where: exists) { choose(fallback) }
    }
}

/// What was pushed out of the message box, so one click can bring it back.
public struct SetAside: Equatable, Sendable {
    public let input: DraftInput
    /// The input was an unchanged message from the transcript when it was set aside.
    public let isRewoundMessage: Bool
}

/// Everything one message box, and the question cards over it, hold that isn't sent yet. It lives
/// outside the views, so a pane that shows something else for a while gives it back unchanged.
@MainActor @Observable
public final class DraftBox {
    public var text = ""
    public var attachments: [Attachment] = []
    /// Where the insertion point is; nil while there's a selection.
    public var caret: Int?
    public private(set) var caretRequest: CaretRequest?
    /// Bumped to ask the message box for the keyboard.
    public private(set) var focusRequests = 0
    public private(set) var answers: [ApprovalID: QuestionDraft] = [:]
    /// Only a new chat's box holds any.
    public var picks = NewChatPicks()
    /// Everything pushed out of the box and not yet brought back, the latest last.
    private var aside: [SetAside] = []
    /// The original input of a message brought into the box from the transcript.
    private var placed: DraftInput?

    public init() {}

    public var input: DraftInput { DraftInput(text: text, attachments: attachments) }
    public var hasInput: Bool { !input.isEmpty }
    public var setAside: SetAside? { aside.last }
    /// The draft a `put` would set aside.
    public var draftAtRisk: DraftInput? { hasInput && input != placed ? input : nil }

    public func focus() { focusRequests += 1 }

    public func moveCaret(to offset: Int) {
        caret = offset
        caretRequest = CaretRequest(offset: offset)
    }

    /// Takes a rewound or resent message into the box, setting aside any draft there.
    public func put(_ text: String, attachments: [Attachment] = []) {
        if let draft = draftAtRisk { aside.append(SetAside(input: draft, isRewoundMessage: false)) }
        let message = DraftInput(text: text, attachments: attachments)
        replace(with: message)
        placed = message
    }

    /// Swaps what was last set aside with what's in the box.
    public func restoreSetAside() {
        guard let restored = aside.popLast() else { return }
        let current = input
        if !current.isEmpty {
            aside.append(SetAside(input: current, isRewoundMessage: current == placed))
        }
        placed = restored.isRewoundMessage ? restored.input : nil
        replace(with: restored.input)
    }

    public func dismissSetAside() { _ = aside.popLast() }

    /// After a send. A draft set aside earlier stays on offer; a swapped-out rewound message is stale.
    public func clearInput() {
        text = ""
        attachments = []
        caret = nil
        placed = nil
        aside.removeAll(where: \.isRewoundMessage)
    }

    /// Replaces what's in the box, with the caret at the end, and takes the keyboard.
    private func replace(with new: DraftInput) {
        text = new.text
        attachments = new.attachments
        moveCaret(to: (new.text as NSString).length)
        focus()
    }

    public func answers(for question: ApprovalID) -> QuestionDraft { answers[question] ?? QuestionDraft() }

    public func updateAnswers(for question: ApprovalID, _ change: (inout QuestionDraft) -> Void) {
        var draft = answers(for: question)
        change(&draft)
        answers[question] = draft
    }

    /// Answers to questions that were answered, skipped or lapsed are of no use.
    public func keepAnswers(for questions: Set<ApprovalID>) {
        let kept = answers.filter { questions.contains($0.key) }
        if kept.count != answers.count { answers = kept }
    }
}

/// Whose unsent input a box holds. A new chat has no agent yet, so its pane stands in for it.
public enum DraftKey: Hashable, Sendable {
    case agent(AgentID)
    case newChat(pane: UUID)
}

/// Every unsent draft in the app, in memory only: a draft is never written to disk.
@MainActor
public final class DraftStore {
    private var boxes: [DraftKey: DraftBox] = [:]

    public init() {}

    public func box(for key: DraftKey) -> DraftBox {
        if let box = boxes[key] { return box }
        let box = DraftBox()
        boxes[key] = box
        return box
    }

    public func discard(agent: AgentID) { boxes[.agent(agent)] = nil }

    /// Keeps up with the panes: a closed one takes its new chat along, and a pane that starts
    /// showing a new chat for a project has that project picked.
    public func follow(_ old: [PaneLayout.Pane], to new: [PaneLayout.Pane]) {
        keepNewChats(in: Set(new.map(\.id)))
        for pane in new where !old.contains(where: { $0.id == pane.id && $0.content == pane.content }) {
            if case .newChat(let folder?) = pane.content { box(for: .newChat(pane: pane.id)).picks.choose(folder) }
        }
    }

    /// Closing a pane takes the new chat in it along.
    public func keepNewChats(in panes: Set<UUID>) {
        boxes = boxes.filter { key, _ in
            if case .newChat(let pane) = key { panes.contains(pane) } else { true }
        }
    }
}
