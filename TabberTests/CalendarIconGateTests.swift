import Testing
@testable import Tabber

@Suite struct CalendarIconGateDecisionTests {
    private let build = "Version 27.2 (Build 27C5) 1"

    @Test func aSupportedMacOSUsesIt() {
        #expect(CalendarIconGate.decide(osMajor: 27, switchedOff: false, latched: nil, build: build) == .use)
    }

    @Test func theKillSwitchWinsOverEverything() {
        #expect(CalendarIconGate.decide(osMajor: 99, switchedOff: true, latched: build, build: build) == .switchedOff)
    }

    @Test func anUntestedMacOSIsRefused() {
        #expect(CalendarIconGate.decide(osMajor: 28, switchedOff: false, latched: nil, build: build)
            == .untested(major: 28))
        #expect(CalendarIconGate.decide(osMajor: 26, switchedOff: false, latched: nil, build: build)
            == .untested(major: 26))
        #expect(CalendarIconGate.decide(osMajor: 25, switchedOff: false, latched: nil, build: build)
            == .untested(major: 25))
    }

    @Test func theLatchHoldsOnlyForItsOwnBuild() {
        #expect(CalendarIconGate.decide(osMajor: 27, switchedOff: false, latched: build, build: build)
            == .failedBefore(build: build))
        #expect(CalendarIconGate.decide(osMajor: 27, switchedOff: false, latched: "older", build: build) == .use)
    }

    @Test func theHelperReadsTheSameKillSwitchAsTabber() {
        #expect(CalendarIconGate.killSwitchKey == PrefKey.disableCalendarIcon)
    }
}

@Suite struct CalendarIconAttemptTests {
    @Test func aCrashTurnsItOffAtOnce() {
        var attempts = CalendarIconGate.Attempts()
        #expect(attempts.record(.crashed) == .offForThisBuild)
    }

    @Test func failuresAreRetriedUntilTheLimit() {
        var attempts = CalendarIconGate.Attempts()
        #expect(attempts.record(.failed) == .tryAgainLater)
        #expect(attempts.record(.failed) == .tryAgainLater)
        #expect(attempts.record(.failed) == .offForThisBuild)
        #expect(attempts.failuresInARow == CalendarIconGate.failureLimit)
    }

    @Test func onlyFailuresInARowCount() {
        var attempts = CalendarIconGate.Attempts()
        #expect(attempts.record(.failed) == .tryAgainLater)
        #expect(attempts.record(.failed) == .tryAgainLater)
        #expect(attempts.record(.succeeded) == .installed)
        #expect(attempts.failuresInARow == 0)
        #expect(attempts.record(.failed) == .tryAgainLater)
        #expect(attempts.record(.failed) == .tryAgainLater)
    }
}
