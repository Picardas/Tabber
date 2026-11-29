import Testing
@testable import Tabber

@Suite struct HandBackTests {
    private let back = NativeSwitcherRestore(shortcutBack: true, windowCycleBack: true)
    private let stuck = NativeSwitcherRestore(shortcutBack: false, windowCycleBack: true)

    @Test func aRestoredShortcutLetsTheHotKeyGoAndQuitsTheGuard() {
        #expect(HandBack.steps(restore: back, retrying: false, holdsHotKey: true)
            == [.unregister, .stopGuard(quit: true), .finish])
        #expect(HandBack.steps(restore: back, retrying: true, holdsHotKey: true)
            == [.unregister, .stopGuard(quit: true), .finish])
    }

    @Test func onlyHotKey27StillOffLetsTheShortcutGoAndLeavesTheRestToTheGuard() {
        let restore = NativeSwitcherRestore(shortcutBack: true, windowCycleBack: false)
        #expect(!restore.everythingBack)
        #expect(HandBack.steps(restore: restore, retrying: false, holdsHotKey: true)
            == [.unregister, .stopGuard(quit: false), .finish])
    }

    @Test func aShortcutThatWontComeBackKeepsTheHotKeyAndTellsTheUserOnce() {
        let steps = HandBack.steps(restore: stuck, retrying: false, holdsHotKey: true)
        #expect(steps == [.stopGuard(quit: false), .keepAnswering, .tellUser])
        #expect(!steps.contains(.unregister))
    }

    @Test func aRetryThatStillFailsKeepsAnsweringWithoutTellingAgain() {
        #expect(HandBack.steps(restore: stuck, retrying: true, holdsHotKey: true) == [.keepAnswering])
    }

    @Test func aRetryThatWorksFinishesTheHandBack() {
        #expect(HandBack.steps(restore: back, retrying: true, holdsHotKey: true).last == .finish)
    }

    @Test func withoutTheHotKeyAFailedRestoreIsLeftToTheGuardAsBefore() {
        // Pause while ⌘⇥ wasn't Tabber's: there's nothing to keep answering with.
        #expect(HandBack.steps(restore: stuck, retrying: false, holdsHotKey: false)
            == [.unregister, .stopGuard(quit: false), .finish])
    }

    @Test func aRetryDuringASessionWaitsForItToEnd() {
        #expect(HandBack.retryTiming(sessionActive: true) == .afterSession)
        #expect(HandBack.retryTiming(sessionActive: false) == .now)
    }

    @Test func aLaunchRestoreIsNeverRetriedWhileTabberHasTheShortcut() {
        // Owned: the marker is Tabber's own, and a restore would put both switchers on ⌘⇥.
        for status: ShortcutStatus in [.starting, .owned, .restoreFailed(pausing: false), .restoreFailed(pausing: true)] {
            #expect(!HandBack.retriesLaunchRestore(status: status), "\(status)")
        }
    }

    @Test func aLaunchRestoreIsRetriedWhileTheShortcutIsntTabbers() {
        for status: ShortcutStatus in [.switchedOff, .untested(major: 28), .safeMode(crashes: 2),
                                       .unprotected, .takenElsewhere] {
            #expect(HandBack.retriesLaunchRestore(status: status), "\(status)")
        }
    }

    /// The ledger refusing to turn ⌘⇥ back on, as `SwitcherController` hands back over it: at every
    /// point the system switcher or Tabber's hot key answers ⌘⇥, and once a retry works only the
    /// system switcher does.
    @Test func aRefusedRestoreNeverLeavesTheShortcutWithNobody() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        let ledger = NativeSwitcherLedger(isEnabled: hotKeys.isEnabled, setEnabled: hotKeys.set,
                                          store: store, key: "test.savedNativeSwitcherState")
        #expect(ledger.takeOver() == nil)
        var registered = true
        func handBack(retrying: Bool) -> [HandBack.Step] {
            _ = ledger.restore()
            let restore = NativeSwitcherRestore(shortcutBack: !ledger.hasMarker, windowCycleBack: true)
            let steps = HandBack.steps(restore: restore, retrying: retrying, holdsHotKey: registered)
            if steps.contains(.unregister) { registered = false }
            return steps
        }

        hotKeys.refusingEnable = [1]
        #expect(handBack(retrying: false).contains(.keepAnswering))
        #expect(registered || hotKeys.state[0])
        #expect(handBack(retrying: true) == [.keepAnswering])
        #expect(registered || hotKeys.state[0])

        hotKeys.refusingEnable = []
        #expect(handBack(retrying: true).last == .finish)
        #expect(!registered)
        #expect(hotKeys.state == [true, true])
    }

    /// ⌘⇥ back on but ⌘⇧⇥ refused: the hand-back keeps Tabber's hot keys, and each press, decided by
    /// its own system hot key (`NativeSwitcherLedger.hotKeyID`), is answered by exactly one switcher.
    @Test func aHalfRestoredShortcutIsKeptAndEachDirectionAnsweredOnce() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        let ledger = NativeSwitcherLedger(isEnabled: hotKeys.isEnabled, setEnabled: hotKeys.set,
                                          store: store, key: "test.savedNativeSwitcherState")
        #expect(ledger.takeOver() == nil)
        hotKeys.refusingEnable = [2]
        _ = ledger.restore()
        #expect(hotKeys.state == [true, false])
        let restore = NativeSwitcherRestore(shortcutBack: !ledger.hasMarker, windowCycleBack: true)
        let steps = HandBack.steps(restore: restore, retrying: false, holdsHotKey: true)
        #expect(!steps.contains(.unregister))
        for backward in [false, true] {
            // What really answers: the system's ⌘⇥ is hot key 1, its ⌘⇧⇥ hot key 2.
            let systemAnswers = hotKeys.state[backward ? 1 : 0]
            // What Tabber reads before deciding.
            let read = hotKeys.isEnabled(NativeSwitcherLedger.hotKeyID(backward: backward))
            let tabberAnswers = GuardLossPolicy.press(guardReady: false, systemSwitcherIsOn: read) == .open
            #expect(systemAnswers != tabberAnswers, "backward: \(backward)")
        }
    }

    /// Pins why a takeover over a pending hand-back must turn the system switcher off again: a failed
    /// restore can be half done, and `takeOver` then turns both hot keys off once more.
    @Test func aResumeAfterAHalfDoneRestoreTurnsBothHotKeysOffAgain() {
        let hotKeys = FakeHotKeys(), store = MemoryStore()
        let ledger = NativeSwitcherLedger(isEnabled: hotKeys.isEnabled, setEnabled: hotKeys.set,
                                          store: store, key: "test.savedNativeSwitcherState")
        #expect(ledger.takeOver() == nil)
        hotKeys.refusingEnable = [2]
        _ = ledger.restore()
        #expect(hotKeys.state == [true, false])
        #expect(ledger.takeOver() == nil)
        #expect(hotKeys.state == [false, false])
        #expect(ledger.hasMarker)
    }

    @Test func aPendingPauseSaysItsPausing() {
        #expect(HandBack.failedStatus(final: .switchedOff) == .restoreFailed(pausing: true))
        #expect(HandBack.failedStatus(final: .unprotected) == .restoreFailed(pausing: false))
        #expect(HandBack.failedStatus(final: .takenElsewhere) == .restoreFailed(pausing: false))
    }

    @Test func resumeDuringAPendingHandBackTakesTheShortcutBack() {
        for pausing in [false, true] {
            #expect(HandBack.start(pausing: pausing, request: .resume, blocked: nil) == .takeOver)
        }
    }

    @Test func tryAgainDuringAPendingPauseRetriesTheRestore() {
        #expect(HandBack.start(pausing: true, request: .tryAgain, blocked: nil) == .retryRestore)
    }

    @Test func tryAgainDuringAPendingGiveBackTakesTheShortcutBack() {
        #expect(HandBack.start(pausing: false, request: .tryAgain, blocked: nil) == .takeOver)
    }

    @Test func aStartTabberScheduledNeverTakesOverAPendingHandBack() {
        for pausing in [false, true] {
            #expect(HandBack.start(pausing: pausing, request: .automatic, blocked: nil) == .retryRestore)
        }
    }

    @Test func aBlockedStartEndsAPendingHandBackInTheBlocksStatus() {
        for pausing in [false, true] {
            for request in [HandBack.Request.resume, .tryAgain, .automatic] {
                for block in [ShortcutStatus.switchedOff, .untested(major: 28), .safeMode(crashes: 2)] {
                    #expect(HandBack.start(pausing: pausing, request: request, blocked: block) == .retarget(to: block))
                }
            }
        }
    }

    @Test func aHandBackEndingInTheKillSwitchShowsAsPausedAndNoOtherBlockDoes() {
        #expect(HandBack.failedStatus(final: .switchedOff).isPaused)
        #expect(!HandBack.failedStatus(final: .untested(major: 28)).isPaused)
        #expect(!HandBack.failedStatus(final: .safeMode(crashes: 2)).isPaused)
    }
}
