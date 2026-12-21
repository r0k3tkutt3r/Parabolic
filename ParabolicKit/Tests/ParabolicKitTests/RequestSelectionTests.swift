import Testing
@testable import ParabolicKit

@Suite struct RequestSelectionTests {
    private func permission(_ id: String) -> PendingRequest { PendingRequest(id: "approval-\(id)", kind: .permission) }
    private let question = PendingRequest(id: "question-q", kind: .question)

    @Test func nothingIsSelectedUntilReturnReviewsTheRequest() {
        let selection = RequestSelection()
        #expect(selection.target(in: [permission("a")]) == nil)
    }

    @Test func reviewingShowsAndSelectsTheOldestPermission() {
        var selection = RequestSelection()
        let pending = [permission("a"), permission("b")]
        #expect(selection.review(pending) == "approval-a")
        #expect(selection.target(in: pending) == "approval-a")
    }

    @Test func aQuestionIsShownButNeverSelected() {
        var selection = RequestSelection()
        let pending = [question]
        #expect(selection.review(pending) == "question-q")
        #expect(selection.target(in: pending) == nil)
    }

    @Test func aPermissionBehindAQuestionIsTheOneSelected() {
        var selection = RequestSelection()
        let pending = [question, permission("a")]
        #expect(selection.review(pending) == "approval-a")
        #expect(selection.target(in: pending) == "approval-a")
    }

    @Test func aRequestArrivingWhileSelectedEndsTheSelection() {
        var selection = RequestSelection()
        _ = selection.review([permission("a")])
        let later = [permission("a"), permission("b")]
        #expect(selection.target(in: later) == nil)
        selection.reconcile(later)
        // The newcomer going away again must not bring the old selection back.
        #expect(selection.target(in: [permission("a")]) == nil)
    }

    @Test func oneRequestReplacingAnotherEndsTheSelection() {
        var selection = RequestSelection()
        _ = selection.review([permission("a")])
        #expect(selection.target(in: [permission("b")]) == nil)
    }

    @Test func resolvingTheSelectedRequestEndsTheSelection() {
        var selection = RequestSelection()
        _ = selection.review([permission("a"), permission("b")])
        let after = [permission("b")]
        #expect(selection.target(in: after) == nil)
        selection.reconcile(after)
        #expect(selection.target(in: after) == nil)
    }

    @Test func reviewingWithNothingWaitingSelectsNothing() {
        var selection = RequestSelection()
        _ = selection.review([permission("a")])
        #expect(selection.review([]) == nil)
        #expect(selection.target(in: [permission("a")]) == nil)
    }

    @Test func clearingEndsTheSelection() {
        var selection = RequestSelection()
        _ = selection.review([permission("a")])
        selection.clear()
        #expect(selection.target(in: [permission("a")]) == nil)
    }
}

@Suite struct ReturnKeyTests {
    private func action(_ modifiers: KeyModifiers = [], marked: Bool = false, empty: Bool = true,
                        returnSends: Bool, request: Bool = true) -> ReturnKey.Action {
        ReturnKey.action(modifiers: modifiers, hasMarkedText: marked, isEmpty: empty, returnSends: returnSends, hasRequest: request)
    }

    @Test(arguments: [false, true]) func returnInAnEmptyBoxReviewsAWaitingRequest(returnSends: Bool) {
        #expect(action(returnSends: returnSends) == .reviewRequest)
    }

    @Test(arguments: [false, true]) func inputMethodCompositionNeverReviewsOrSends(returnSends: Bool) {
        #expect(action(marked: true, returnSends: returnSends) == .leaveToTextView)
        #expect(action(.command, marked: true, empty: false, returnSends: returnSends) == .leaveToTextView)
        #expect(action(marked: true, empty: false, returnSends: returnSends) == .leaveToTextView)
    }

    @Test(arguments: [false, true]) func aBoxWithTextNeverReviews(returnSends: Bool) {
        #expect(action(empty: false, returnSends: returnSends) != .reviewRequest)
    }

    @Test func withoutARequestAnEmptyBoxKeepsItsOwnBehavior() {
        #expect(action(returnSends: false, request: false) == .leaveToTextView)
        #expect(action(returnSends: true, request: false) == .send)
    }

    @Test func commandReturnSendsWhicheverKeyIsSet() {
        #expect(action(.command, empty: false, returnSends: false) == .send)
        #expect(action(.command, empty: false, returnSends: true) == .send)
        #expect(action([.command, .option], empty: false, returnSends: false) == .leaveToTextView)
    }

    @Test func plainReturnSendsOnlyWhenSettingsSaySo() {
        #expect(action(empty: false, returnSends: true) == .send)
        #expect(action(empty: false, returnSends: false) == .leaveToTextView)
        #expect(action(.shift, empty: false, returnSends: true) == .leaveToTextView)
    }

    @Test func aModifiedReturnNeverReviews() {
        for modifiers: KeyModifiers in [.shift, .option, .control] {
            #expect(action(modifiers, returnSends: false) != .reviewRequest)
        }
    }
}

@Suite struct CardKeyTests {
    @Test func plainReturnAllowsAndPlainEscapeDenies() {
        #expect(CardKey.action(.returnKey, modifiers: [], isRepeat: false) == .answer(.allowOnce))
        #expect(CardKey.action(.escape, modifiers: [], isRepeat: false) == .answer(.deny))
    }

    @Test(arguments: [CardKey.returnKey, .escape]) func aModifiedKeyNeverAnswers(key: CardKey) {
        for modifiers: KeyModifiers in [.command, .option, .control, .shift] {
            #expect(CardKey.action(key, modifiers: modifiers, isRepeat: false) == .type)
        }
    }

    @Test(arguments: [CardKey.returnKey, .escape]) func aHeldKeyNeverAnswers(key: CardKey) {
        #expect(CardKey.action(key, modifiers: [], isRepeat: true) == .ignore)
    }

    @Test func tabLeavesAndAnythingElseIsTyping() {
        #expect(CardKey.action(.tab, modifiers: [], isRepeat: false) == .leave)
        #expect(CardKey.action(.other, modifiers: [], isRepeat: false) == .type)
        #expect(CardKey.action(.other, modifiers: [], isRepeat: true) == .type)
    }
}
