import Testing
@testable import Tabber

@Suite struct SessionTickTests {
    @Test func thePollStaysAt10Milliseconds() {
        #expect(SessionTick.pollInterval == .milliseconds(10))
    }

    @Test func aLatePollStaysUnderOne60HzFrame() {
        #expect(SessionTick.leeway > .milliseconds(2))
        #expect(SessionTick.pollInterval + SessionTick.leeway < SessionTick.frameAt60Hz)
    }

    @Test func theSessionsTicksAreCountedByKind() {
        var count = SessionTick.Count()
        for kind: SessionTick.Kind in [.poll, .poll, .safetyPoll, .watch, .poll] { count.record(kind) }
        #expect(count.line == "Session ticks: 5 (poll 3, safety poll 1, watch 1)")
        #expect(SessionTick.Count().line == "Session ticks: 0 (poll 0, safety poll 0, watch 0)")
    }

    @Test func theSafetyPollTheGraceAndTheMissedReleaseBound() {
        #expect(SessionTick.safetyInterval == .milliseconds(50))
        #expect(SessionTick.handoffGrace == .milliseconds(20))
        #expect(SessionTick.missedReleaseBound == .milliseconds(55))
        // The grace is two 10 ms polls: B0's late deliveries (up to 19 ms after makeKey) fall inside it.
        #expect(SessionTick.handoffGrace == SessionTick.pollInterval * 2)
    }

    /// The commit line's sources ("Switching apps: ⌘ released (modifiers)").
    @Test func eachTickSourceHasAStableLogName() {
        #expect(SessionTick.Source.allCases.map(\.rawValue) == ["poll", "safety poll", "watch", "modifiers", "key change"])
        #expect(SessionTick.Source(.safetyPoll) == .safetyPoll && SessionTick.Source(.watch) == .watch)
    }

    @Test func theHoldBackIsUnchanged() {
        #expect(SwitcherState.Timing(repeatDelay: 0.5, repeatInterval: 0.1).showDelay == 0.12)
    }
}
