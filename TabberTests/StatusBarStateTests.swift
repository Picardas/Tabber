import Testing
@testable import Tabber

@Suite struct StatusBarStateTests {
    @Test func visibilityFollowsPreferenceAndStoppedFlag() {
        #expect(!StatusBarState(showMenuBarIcon: false, status: .owned).isVisible)
        #expect(StatusBarState(showMenuBarIcon: true, status: .owned).isVisible)
        #expect(!StatusBarState(showMenuBarIcon: true, status: .owned, stopped: true).isVisible)
        #expect(!StatusBarState(showMenuBarIcon: false, status: .switchedOff, stopped: true).isVisible)
    }

    @Test func pausedAppearanceAndMenuActionFollowThePausedChoice() {
        let paused = StatusBarState(showMenuBarIcon: true, status: .switchedOff)
        #expect(paused.isPaused)
        #expect(paused.appearsDisabled)
        #expect(paused.pauseAction == .resume)
        #expect(!paused.toggledPaused)

        for status: ShortcutStatus in [.starting, .owned, .takenElsewhere, .untested(major: 27),
                                       .safeMode(crashes: 2), .unprotected, .restoreFailed(pausing: false)] {
            let active = StatusBarState(showMenuBarIcon: true, status: status)
            #expect(!active.isPaused, "\(status)")
            #expect(!active.appearsDisabled, "\(status)")
            #expect(active.pauseAction == .pause, "\(status)")
            #expect(active.toggledPaused, "\(status)")
        }
    }

    @Test func aPauseStillHandingBackShowsAsPausedAndOffersResume() {
        let paused = StatusBarState(showMenuBarIcon: true, status: .restoreFailed(pausing: true))
        #expect(paused.isPaused)
        #expect(paused.appearsDisabled)
        #expect(paused.pauseAction == .resume)
        #expect(!paused.toggledPaused)
    }
}
