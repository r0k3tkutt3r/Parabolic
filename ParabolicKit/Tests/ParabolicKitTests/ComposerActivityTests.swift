import Testing
@testable import ParabolicKit

@Suite struct ComposerActivityTests {
    @Test func startsOnceWhenAnEligibleTurnBegins() {
        let idle = ComposerActivity(status: .idle, permitsBand: true)
        let working = ComposerActivity(status: .working, permitsBand: true)
        #expect(working.startsSweep(after: idle))
        #expect(!working.startsSweep(after: working))
        #expect(working.startsSweep(after: ComposerActivity(status: .finished, permitsBand: true)))
    }

    @Test func interruptionsStopTheBandAndResumingDoesNotReplayIt() {
        let working = ComposerActivity(status: .working, permitsBand: true)
        for interruption in [
            ComposerActivity(status: .working, permitsBand: false),
            ComposerActivity(status: .working, permitsBand: true, hasPendingRequest: true),
            ComposerActivity(status: .awaitingApproval, permitsBand: true),
            ComposerActivity(status: .waitingForReset, permitsBand: true),
        ] {
            #expect(!interruption.showsBand)
            #expect(!working.startsSweep(after: interruption))
        }
        #expect(!ComposerActivity(status: .error, permitsBand: true).showsBand)
        #expect(!ComposerActivity(status: .finished, permitsBand: true).showsBand)
    }
}
