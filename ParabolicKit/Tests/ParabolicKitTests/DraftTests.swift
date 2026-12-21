import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct DraftTests {
    private let file = Attachment(url: URL(filePath: "/tmp/a.txt"))
    private let other = Attachment(url: URL(filePath: "/tmp/b.txt"))

    @Test func eachAgentKeepsItsOwnInputAcrossSwitches() {
        let store = DraftStore()
        let a = AgentID(), b = AgentID()
        let boxA = store.box(for: .agent(a))
        boxA.text = "half a thought"
        boxA.attachments = [file]
        boxA.caret = 4
        store.box(for: .agent(b)).text = "for b"
        #expect(store.box(for: .agent(a)) === boxA)
        #expect(store.box(for: .agent(a)).text == "half a thought")
        #expect(store.box(for: .agent(a)).attachments == [file])
        #expect(store.box(for: .agent(a)).caret == 4)
        #expect(store.box(for: .agent(b)).text == "for b")
    }

    @Test func eachNewChatPaneHasItsOwnDraft() {
        let store = DraftStore()
        let first = UUID(), second = UUID()
        store.box(for: .newChat(pane: first)).text = "one"
        #expect(store.box(for: .newChat(pane: second)).text.isEmpty)
        #expect(store.box(for: .newChat(pane: first)).text == "one")
    }

    @Test func aNewChatDoesNotShareAnAgentsDraft() {
        let store = DraftStore()
        let agent = AgentID(), pane = UUID()
        store.box(for: .agent(agent)).text = "agent draft"
        #expect(store.box(for: .newChat(pane: pane)).text.isEmpty)
    }

    @Test func removingAnAgentDropsItsDraft() {
        let store = DraftStore()
        let agent = AgentID()
        store.box(for: .agent(agent)).text = "gone"
        store.discard(agent: agent)
        #expect(store.box(for: .agent(agent)).text.isEmpty)
    }

    @Test func closingAPaneDropsItsNewChatButNotOthers() {
        let store = DraftStore()
        let kept = UUID(), closed = UUID(), agent = AgentID()
        store.box(for: .newChat(pane: kept)).text = "kept"
        store.box(for: .newChat(pane: closed)).text = "closed"
        store.box(for: .agent(agent)).text = "agent"
        store.keepNewChats(in: [kept])
        #expect(store.box(for: .newChat(pane: kept)).text == "kept")
        #expect(store.box(for: .newChat(pane: closed)).text.isEmpty)
        #expect(store.box(for: .agent(agent)).text == "agent")
    }

    @Test func sendingClearsTheBox() {
        let box = DraftBox()
        box.text = "hello"
        box.attachments = [file]
        box.caret = 2
        box.clearInput()
        #expect(!box.hasInput)
        #expect(box.caret == nil)
    }

    @Test func answersAreKeptPerQuestionUntilTheQuestionResolves() {
        let box = DraftBox()
        let q1 = ApprovalID("q1"), q2 = ApprovalID("q2")
        box.updateAnswers(for: q1) { $0.picked["scope"] = ["All"] }
        box.updateAnswers(for: q2) { $0.otherText["x"] = "typed" }
        #expect(box.answers(for: q1).picked["scope"] == ["All"])
        box.keepAnswers(for: [q2])
        #expect(box.answers(for: q1) == QuestionDraft())
        #expect(box.answers(for: q2).otherText["x"] == "typed")
    }

    @Test func puttingAMessageOverADraftSetsItAsideAndRestoreSwapsThemBack() {
        let box = DraftBox()
        box.text = "my draft"
        box.attachments = [file]
        box.put("old message", attachments: [other])
        #expect(box.input == DraftInput(text: "old message", attachments: [other]))
        #expect(box.setAside?.input == DraftInput(text: "my draft", attachments: [file]))
        box.restoreSetAside()
        #expect(box.input == DraftInput(text: "my draft", attachments: [file]))
        #expect(box.setAside?.input == DraftInput(text: "old message", attachments: [other]))
        #expect(box.setAside?.isRewoundMessage == true)
        box.restoreSetAside()
        #expect(box.text == "old message")
        #expect(box.draftAtRisk == nil)
        #expect(box.setAside?.input.text == "my draft")
        box.restoreSetAside()
        #expect(box.setAside?.isRewoundMessage == true)
    }

    @Test func puttingIntoAnEmptyBoxSetsNothingAside() {
        let box = DraftBox()
        box.put("old message")
        #expect(box.setAside == nil)
        #expect(box.text == "old message")
        #expect(box.caret == 11)
    }

    @Test func aWhitespaceOnlyBoxHoldsNoDraft() {
        let box = DraftBox()
        box.text = " \n"
        #expect(!box.hasInput)
        box.put("old")
        #expect(box.setAside == nil)
    }

    @Test func rewindingFurtherKeepsTheDraftNotTheUneditedMessage() {
        let box = DraftBox()
        box.text = "my draft"
        box.put("second")
        #expect(box.draftAtRisk == nil)
        box.put("first")
        box.restoreSetAside()
        #expect(box.text == "my draft")
    }

    @Test func aSecondDraftDoesNotPushOutTheFirst() {
        let box = DraftBox()
        box.text = "one"
        box.put("message")
        box.text = "two"
        box.put("earlier message")
        #expect(box.setAside?.input.text == "two")
        box.dismissSetAside()
        #expect(box.setAside?.input.text == "one")
    }

    @Test func sendingTheRewoundMessageKeepsTheDraftOnOffer() {
        let box = DraftBox()
        box.text = "my draft"
        box.put("old message")
        box.clearInput()
        #expect(box.setAside?.input.text == "my draft")
        box.restoreSetAside()
        #expect(box.text == "my draft")
        #expect(box.setAside == nil)
    }

    @Test func sendingARestoredDraftKeepsAnEditedRewoundMessage() {
        let box = DraftBox()
        box.text = "my draft"
        box.put("old message")
        box.attachments = [file]
        box.restoreSetAside()
        #expect(box.text == "my draft")
        box.clearInput()
        box.restoreSetAside()
        #expect(box.input == DraftInput(text: "old message", attachments: [file]))
        #expect(box.draftAtRisk == box.input)
    }

    @Test func sendingARestoredDraftDropsTheRewoundMessage() {
        let box = DraftBox()
        box.text = "my draft"
        box.put("old message")
        box.restoreSetAside()
        box.clearInput()
        #expect(box.setAside == nil)
    }
}

@Suite struct RewindSummaryTests {
    private func user(_ id: String) -> TranscriptItem { .user(id: id, text: id, attachments: []) }
    private func end(_ id: String, checkpoint: String? = "cp") -> TranscriptItem {
        .turnEnd(id: id, summary: TurnSummary(finalText: "", checkpoint: checkpoint))
    }
    private func reply(_ id: String) -> TranscriptItem { .assistant(id: id, text: id, isStreaming: false) }

    @Test func theLastExchangeAloneNeedsNoQuestion() throws {
        let items = [user("u1"), reply("r1"), end("e1"), user("u2"), reply("r2"), end("e2")]
        let summary = try #require(RewindSummary(rewindingTo: "u2", in: items))
        #expect(summary.laterMessages == 0)
        #expect(!summary.needsConfirmation(displacingDraft: false))
        #expect(summary.needsConfirmation(displacingDraft: true))
    }

    @Test func rewindingFurtherBackCountsEachLaterMessage() throws {
        let items = [user("u1"), end("e1"), user("u2"), end("e2"), user("u3"), end("e3")]
        let summary = try #require(RewindSummary(rewindingTo: "u1", in: items))
        #expect(summary.laterMessages == 2)
        #expect(summary.needsConfirmation(displacingDraft: false))
    }

    @Test func theFirstTurnStartsTheConversationOver() throws {
        let items = [user("u1"), end("e1"), user("u2"), end("e2")]
        #expect(try #require(RewindSummary(rewindingTo: "u1", in: items)).startsOver)
        #expect(try !#require(RewindSummary(rewindingTo: "u2", in: items)).startsOver)
    }

    @Test func aTurnWithoutACheckpointCannotBeContinuedFrom() throws {
        let items = [user("u1"), end("e1", checkpoint: nil), user("u2")]
        let summary = try #require(RewindSummary(rewindingTo: "u2", in: items))
        #expect(summary.startsOver)
        #expect(summary.needsConfirmation(displacingDraft: false))
    }

    @Test func theExplanationSaysWhatGoesAndWhatStays() throws {
        let items = [user("u1"), end("e1"), user("u2"), end("e2"), user("u3"), end("e3")]
        let one = try #require(RewindSummary(rewindingTo: "u2", in: items)).explanation(displacingDraft: false)
        #expect(one.contains("1 later message with its replies"))
        #expect(one.contains("Files on disk stay as they are."))
        #expect(!one.contains("starts over"))
        #expect(!one.contains("draft"))
        let first = try #require(RewindSummary(rewindingTo: "u1", in: items)).explanation(displacingDraft: true)
        #expect(first.contains("2 later messages"))
        #expect(first.contains("starts over"))
        #expect(first.contains("draft is set aside"))
    }

    @Test func onlyAUsersMessageCanBeRewoundTo() {
        #expect(RewindSummary(rewindingTo: "r1", in: [user("u1"), reply("r1")]) == nil)
        #expect(RewindSummary(rewindingTo: "missing", in: [user("u1")]) == nil)
    }
}
