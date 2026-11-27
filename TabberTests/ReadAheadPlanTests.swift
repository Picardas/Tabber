import Testing
@testable import Tabber

@Suite struct ReadAheadPlanTests {
    @Test func noReadAheadWhileASessionIsOpen() {
        #expect(!ReadAheadPlan.runs(sessionActive: true))
        #expect(ReadAheadPlan.runs(sessionActive: false))
    }

    @Test func noSpacesReadAheadAfterAFreshGoodRead() {
        #expect(!ReadAheadPlan.readsSpaces(wanted: true, available: true, lastGoodAge: .milliseconds(1_100)))
    }

    /// A desktop change forgets the last good read (`WindowSpaces.forgetLastGood`), so its age is gone.
    @Test func oneAfterASpaceChangeOrWithNoReadYet() {
        #expect(ReadAheadPlan.readsSpaces(wanted: true, available: true, lastGoodAge: nil))
    }

    @Test func oneOnceTheLastGoodReadIsTwoSecondsOld() {
        #expect(ReadAheadPlan.readsSpaces(wanted: true, available: true, lastGoodAge: .seconds(2)))
        #expect(ReadAheadPlan.readsSpaces(wanted: true, available: true, lastGoodAge: .seconds(30)))
    }

    @Test func noneWhenNotWantedOrNotAvailable() {
        #expect(!ReadAheadPlan.readsSpaces(wanted: false, available: true, lastGoodAge: nil))
        #expect(!ReadAheadPlan.readsSpaces(wanted: true, available: false, lastGoodAge: nil))
    }
}
