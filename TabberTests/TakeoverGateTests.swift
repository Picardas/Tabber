import Testing
@testable import Tabber

@Suite struct TakeoverGateTests {
    @Test func aSupportedMacOSWithNoCrashesTakesOver() {
        #expect(TakeoverGate.blocked(osMajor: 27, switchedOff: false, launch: .normal) == nil)
    }

    @Test func theKillSwitchWins() {
        #expect(TakeoverGate.blocked(osMajor: 27, switchedOff: true, launch: .safeMode(crashes: 3)) == .switchedOff)
    }

    @Test func anUntestedMacOSKeepsTheSystemSwitcher() {
        #expect(TakeoverGate.blocked(osMajor: 28, switchedOff: false, launch: .normal) == .untested(major: 28))
        #expect(TakeoverGate.blocked(osMajor: 26, switchedOff: false, launch: .normal) == .untested(major: 26))
        #expect(TakeoverGate.blocked(osMajor: 25, switchedOff: false, launch: .normal) == .untested(major: 25))
    }

    @Test func safeModeKeepsTheSystemSwitcher() {
        #expect(TakeoverGate.blocked(osMajor: 27, switchedOff: false, launch: .safeMode(crashes: 2)) == .safeMode(crashes: 2))
    }

    @Test func onlySomeReasonsCanBeRetried() {
        #expect(ShortcutStatus.takenElsewhere.canRetry)
        #expect(ShortcutStatus.safeMode(crashes: 2).canRetry)
        #expect(ShortcutStatus.switchedOff.canRetry)
        #expect(!ShortcutStatus.untested(major: 28).canRetry)
        #expect(!ShortcutStatus.owned.canRetry)
        #expect(!ShortcutStatus.starting.canRetry)
        #expect(ShortcutStatus.unprotected.canRetry)
        #expect(ShortcutStatus.restoreFailed(pausing: false).canRetry)
        #expect(ShortcutStatus.restoreFailed(pausing: true).canRetry)
    }

    @Test func nothingIsSaidBeforeTheFirstAttemptOrWhileTabberHasTheShortcut() {
        #expect(!ShortcutStatus.starting.hasMessage)
        #expect(!ShortcutStatus.owned.hasMessage)
        #expect(ShortcutStatus.takenElsewhere.hasMessage)
        #expect(ShortcutStatus.switchedOff.hasMessage)
        #expect(ShortcutStatus.untested(major: 28).hasMessage)
        #expect(ShortcutStatus.safeMode(crashes: 2).hasMessage)
        #expect(ShortcutStatus.unprotected.hasMessage)
        #expect(ShortcutStatus.restoreFailed(pausing: false).hasMessage)
        #expect(ShortcutStatus.restoreFailed(pausing: true).hasMessage)
    }

    @Test func settingsAlwaysOpensOnFirstLaunch() {
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: true, status: .owned, notifiedUntestedMajor: nil))
    }

    @Test func settingsOpensWhenSomethingNeedsTheUser() {
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .takenElsewhere, notifiedUntestedMajor: nil))
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .safeMode(crashes: 2), notifiedUntestedMajor: nil))
        for pausing in [false, true] {
            #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .restoreFailed(pausing: pausing), notifiedUntestedMajor: nil))
        }
    }

    @Test func settingsStaysClosedForTheUsersOwnChoiceOrWhenAllIsWell() {
        #expect(!SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .owned, notifiedUntestedMajor: nil))
        #expect(!SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .switchedOff, notifiedUntestedMajor: nil))
        #expect(!SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .starting, notifiedUntestedMajor: nil))
    }

    @Test func anUnprotectedStartIsRetriedBeforeSettingsOpens() {
        #expect(!SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .unprotected, notifiedUntestedMajor: nil))
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: true, status: .unprotected, notifiedUntestedMajor: nil))
    }

    @Test func anUntestedMacOSIsMentionedOncePerVersion() {
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .untested(major: 28), notifiedUntestedMajor: nil))
        #expect(!SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .untested(major: 28), notifiedUntestedMajor: 28))
        #expect(SettingsAutoOpen.shouldOpen(firstLaunch: false, status: .untested(major: 29), notifiedUntestedMajor: 28))
    }

    @Test func onlyAPauseOrAPauseStillHandingBackShowsAsPaused() {
        #expect(ShortcutStatus.switchedOff.isPaused)
        #expect(ShortcutStatus.restoreFailed(pausing: true).isPaused)
        #expect(!ShortcutStatus.restoreFailed(pausing: false).isPaused)
        for status: ShortcutStatus in [.starting, .owned, .takenElsewhere, .untested(major: 28),
                                       .safeMode(crashes: 2), .unprotected] {
            #expect(!status.isPaused, "\(status)")
        }
    }
}
