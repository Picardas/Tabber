import Testing
@testable import Tabber

@Suite struct ScrollTapDecisionTests {
    @Test func aScrollWithCommandDownWhileWantedIsSwallowed() {
        #expect(ScrollTapDecision.decide(.scroll, wanted: true, commandDown: { true }) == .swallow)
    }

    /// If a stalled main thread hasn't ended the session yet, but ⌘ is up, the scroll passes through.
    @Test func aScrollWithCommandUpPassesEvenWhileWanted() {
        #expect(ScrollTapDecision.decide(.scroll, wanted: true, commandDown: { false }) == .pass)
    }

    @Test func aScrollWhileNotWantedPassesWithoutReadingCommand() {
        var read = false
        #expect(ScrollTapDecision.decide(.scroll, wanted: false, commandDown: { read = true; return true }) == .pass)
        #expect(!read)
    }

    @Test func aDisabledTapIsReenabledOnlyWhileWanted() {
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, commandDown: { false }) == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: false, commandDown: { true }) == .pass)
    }

    @Test func otherEventsPass() {
        #expect(ScrollTapDecision.decide(.other, wanted: true, commandDown: { true }) == .pass)
    }

    @Test func repeatedDisablesWithinWindowTripTheBreaker() {
        var breaker = ScrollTapDecision.Breaker()
        let t0 = ContinuousClock.now
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker, now: t0) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + .seconds(1)) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + .seconds(2)) { false } == .trip)
    }

    @Test func disablesOutsideWindowExpireBeforeTripping() {
        var breaker = ScrollTapDecision.Breaker()
        let t0 = ContinuousClock.now
        let window = ScrollTapDecision.Breaker.window
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker, now: t0) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + .seconds(2)) { false } == .reenable)
        // t0 has aged out by window, so only two disables remain in the window.
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + window) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + window + .milliseconds(500)) { false } == .trip)
    }

    @Test func unwantedDisableDoesNotAdvanceBreaker() {
        var breaker = ScrollTapDecision.Breaker()
        let t0 = ContinuousClock.now
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker, now: t0) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: true, breaker: &breaker,
                                         now: t0 + .seconds(1)) { false } == .reenable)
        #expect(ScrollTapDecision.decide(.tapDisabled, wanted: false, breaker: &breaker,
                                         now: t0 + .seconds(2)) { false } == .pass)
        let tripped = breaker.recordDisable(at: t0 + .seconds(3))
        #expect(tripped)
    }

    @Test func breakerResetClearsEarlierDisables() {
        var breaker = ScrollTapDecision.Breaker()
        let t0 = ContinuousClock.now
        let first = breaker.recordDisable(at: t0)
        let second = breaker.recordDisable(at: t0 + .seconds(1))
        #expect(!first)
        #expect(!second)
        breaker.reset()
        let third = breaker.recordDisable(at: t0 + .seconds(2))
        let fourth = breaker.recordDisable(at: t0 + .seconds(3))
        let fifth = breaker.recordDisable(at: t0 + .seconds(4))
        #expect(!third)
        #expect(!fourth)
        #expect(fifth)
    }
}
