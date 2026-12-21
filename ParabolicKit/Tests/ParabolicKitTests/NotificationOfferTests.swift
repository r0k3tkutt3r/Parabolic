import Testing
@testable import ParabolicKit

@Suite struct NotificationOfferTests {
    private func showing(_ access: NotificationAccess?, working: Bool, dismissed: Bool = false, already: Bool = false) -> Bool {
        var offer = NotificationOffer(isShowing: already)
        offer.update(access: access, working: working, dismissed: dismissed)
        return offer.isShowing
    }

    @Test func offeredOnceAnAgentIsWorkingAndNothingWasDecided() {
        #expect(showing(.undetermined, working: true))
        #expect(!showing(.undetermined, working: false))
    }

    @Test func staysUpAfterTheAgentFinishes() {
        #expect(showing(.undetermined, working: false, already: true))
    }

    @Test(arguments: [NotificationAccess.allowed, .denied, nil])
    func neverShownOnceMacOSHasAnAnswerOrBeforeItIsKnown(access: NotificationAccess?) {
        #expect(!showing(access, working: true, already: true))
    }

    @Test func dismissingItIsFinal() {
        #expect(!showing(.undetermined, working: true, dismissed: true, already: true))
    }
}
