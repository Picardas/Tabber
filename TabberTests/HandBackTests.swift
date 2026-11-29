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
        for status: ShortcutStatus in [.starting, .owned, .restoreFailed] {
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
}
