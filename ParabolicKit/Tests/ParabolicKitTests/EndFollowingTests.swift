import Testing
@testable import ParabolicKit

@Suite struct EndFollowingTests {
    private func reach(_ offset: Double, of content: Double = 1000) -> EndFollowing.Reach {
        EndFollowing.Reach(offset: offset, content: content, container: 400)
    }

    /// Following, at the end of a transcript 1000 tall.
    private var atTheEnd: EndFollowing {
        var following = EndFollowing()
        following.scrolled(from: reach(500), to: reach(600))
        return following
    }

    @Test func scrollingUpStopsItBeforeTheScrollIsOver() {
        var following = atTheEnd
        following.scrolled(from: reach(600), to: reach(598))
        #expect(!following.isOn)
    }

    @Test func aReplyGrowingDoesNotStopIt() {
        var following = atTheEnd
        following.scrolled(from: reach(600), to: reach(600, of: 1200))
        #expect(following.isOn)
        following.scrolled(from: reach(600, of: 1200), to: reach(590, of: 1200))
        #expect(!following.isOn, "but the reader going up from there does")
    }

    @Test func springingBackFromPastTheEndDoesNotStopItThoughTheReplyGrewMeanwhile() {
        var following = atTheEnd
        following.scrolled(from: reach(600), to: reach(640))
        following.scrolled(from: reach(640), to: reach(640, of: 1100))
        following.scrolled(from: reach(640, of: 1100), to: reach(600, of: 1100))
        #expect(following.isOn)
        following.scrolled(from: reach(600, of: 1100), to: reach(580, of: 1100))
        #expect(!following.isOn, "past where it springs back to, it is the reader")
    }

    @Test func rowsFoldingAwayDoNotStopIt() {
        var following = atTheEnd
        following.scrolled(from: reach(600), to: reach(600, of: 900))
        following.scrolled(from: reach(600, of: 900), to: reach(500, of: 900))
        #expect(following.isOn)
    }

    @Test func itResumesAtTheEndOrOnceTheScrollRestsNearIt() {
        var following = EndFollowing()
        following.set(false)
        following.scrolled(from: reach(300), to: reach(550))
        #expect(!following.isOn, "still on the way down")
        following.settled(at: reach(300))
        #expect(!following.isOn, "too far up")
        following.settled(at: reach(550))
        #expect(following.isOn)
        following.set(false)
        following.scrolled(from: reach(550), to: reach(600))
        #expect(following.isOn, "the end itself")
    }
}
