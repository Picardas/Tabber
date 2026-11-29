import Foundation
import Testing
@testable import Tabber

@Suite struct LaunchGuardTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aCleanQuitIsNotACrash() {
        let store = MemoryStore()
        let guardian = LaunchGuard(store: store)
        for minute in 0..<5 {
            #expect(guardian.launch(now: start + Double(minute) * 60) == .normal)
            guardian.cleanExit()
        }
        #expect(store.values[PrefKey.recentCrashes] == nil)
    }

    @Test func oneCrashIsTolerated() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        // No clean exit: it crashed.
        #expect(guardian.launch(now: start + 60) == .normal)
    }

    @Test func twoCrashesWithinTenMinutesMeanSafeMode() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        #expect(guardian.launch(now: start + 120) == .safeMode(crashes: 2))
        // Still in safe mode on the next launch if that one crashed too.
        #expect(guardian.launch(now: start + 180) == .safeMode(crashes: 3))
    }

    @Test func crashesFurtherApartDoNotAddUp() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)                      // crash 1
        #expect(guardian.launch(now: start + 60 + 11 * 60) == .normal)  // crash 2, but crash 1 has expired
    }

    @Test func resetClearsTheCount() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        #expect(guardian.launch(now: start + 120) == .safeMode(crashes: 2))
        guardian.reset()
        guardian.cleanExit()
        #expect(guardian.launch(now: start + 180) == .normal)
    }

    // Safe mode is about recent crashes, not this run: quitting and reopening within
    // the window stays in safe mode until Try Again (reset) or the crashes age out.
    @Test func safeModeOutlivesACleanQuitUntilResetOrExpiry() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        #expect(guardian.launch(now: start + 120) == .safeMode(crashes: 2))
        guardian.cleanExit()
        #expect(guardian.launch(now: start + 180) == .safeMode(crashes: 2))
        guardian.cleanExit()
        #expect(guardian.launch(now: start + 120 + 10 * 60 + 1) == .normal)
    }

    @Test func badOrFutureValuesAreIgnored() {
        let store = MemoryStore()
        store.values[PrefKey.recentCrashes] = ["junk", 3]
        #expect(LaunchGuard(store: store).launch(now: start) == .normal)
        store.values[PrefKey.recentCrashes] = [start.timeIntervalSince1970 + 3600, start.timeIntervalSince1970 + 7200]
        store.values[PrefKey.appRunning] = nil
        #expect(LaunchGuard(store: store).launch(now: start) == .normal)
    }

    @Test func currentBootSessionReturnsNonEmptyUUID() {
        let session = LaunchGuard.currentBootSession()
        #expect(session != nil)
        #expect(session?.isEmpty == false)
    }

    @Test func unclearedMarkerFromDifferentBootSessionDoesNotCountAsCrash() {
        let guardian = LaunchGuard(store: MemoryStore())
        #expect(guardian.launch(now: start, bootSession: "boot-1") == .normal)
        // Hard reboot: marker from "boot-1" was never cleared, now on "boot-2".
        #expect(guardian.launch(now: start + 60, bootSession: "boot-2") == .normal)
        // Another reboot to "boot-3" still does not accumulate crashes or enter safe mode.
        #expect(guardian.launch(now: start + 120, bootSession: "boot-3") == .normal)
        // Same-boot crashes after rebooting still count from 0 up to the safe-mode threshold.
        #expect(guardian.launch(now: start + 180, bootSession: "boot-3") == .normal)
        #expect(guardian.launch(now: start + 240, bootSession: "boot-3") == .safeMode(crashes: 2))
    }

    @Test func nilBootSessionStillCountsUnclearedMarkers() {
        let guardian = LaunchGuard(store: MemoryStore())
        #expect(guardian.launch(now: start, bootSession: nil) == .normal)
        #expect(guardian.launch(now: start + 60, bootSession: nil) == .normal)
        #expect(guardian.launch(now: start + 120, bootSession: nil) == .safeMode(crashes: 2))
    }

    @Test func legacyDoubleMarkerStillCountsAsCrash() {
        let store = MemoryStore()
        let guardian = LaunchGuard(store: store)
        // Legacy marker stored as Double before boot-session tracking.
        store.values[PrefKey.appRunning] = start.timeIntervalSince1970
        #expect(guardian.launch(now: start + 60, bootSession: "boot-1") == .normal)
        // A second crash in the same boot session triggers safe mode.
        #expect(guardian.launch(now: start + 120, bootSession: "boot-1") == .safeMode(crashes: 2))
    }

    // A run in safe mode leaves it when a relaunch would: once fewer than two crashes are left in
    // the window (`safeModeRemaining`).
    @Test func safeModeEndsWhenARelaunchWouldNoLongerBeInIt() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        #expect(guardian.launch(now: start + 120) == .safeMode(crashes: 2))
        // The crash at +60 leaves the window at +660.
        #expect(guardian.safeModeRemaining(now: start + 120) == 540)
        #expect(guardian.safeModeRemaining(now: start + 659) == 1)
        #expect(guardian.safeModeRemaining(now: start + 660) == nil)
        guardian.cleanExit()
        #expect(guardian.launch(now: start + 660) == .normal)
    }

    @Test func aNormalRunHasNoSafeModeToEnd() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        #expect(guardian.safeModeRemaining(now: start) == nil)
        // One crash is tolerated.
        _ = guardian.launch(now: start + 60)
        #expect(guardian.safeModeRemaining(now: start + 60) == nil)
    }

    @Test func tryAgainEndsSafeModeAtOnce() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        _ = guardian.launch(now: start + 120)
        guardian.reset()
        #expect(guardian.safeModeRemaining(now: start + 120) == nil)
    }

    @Test func safeModeNeverLastsLongerThanTheWindow() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 1)
        #expect(guardian.launch(now: start + 2) == .safeMode(crashes: 2))
        // Back-to-back crashes, a second apart: all but that second of the window.
        #expect(guardian.safeModeRemaining(now: start + 2) == LaunchGuard.window - 1)
        for offset in stride(from: 2.0, to: 2 + LaunchGuard.window, by: 37) {
            let remaining = guardian.safeModeRemaining(now: start + offset)
            if let remaining {
                #expect(remaining > 0)
                #expect(remaining <= LaunchGuard.window)
            }
        }
        // Three crashes: it lasts until the second newest leaves the window.
        _ = guardian.launch(now: start + 300)
        #expect(guardian.safeModeRemaining(now: start + 300) == 2 + LaunchGuard.window - 300)
    }

    @Test func aClockSetBackEndsSafeMode() {
        let guardian = LaunchGuard(store: MemoryStore())
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        _ = guardian.launch(now: start + 120)
        // Before the newest crash, it's dated in the future and dropped: one crash is left.
        #expect(guardian.safeModeRemaining(now: start + 100) == nil)
    }

    @Test func askingHowLongSafeModeLastsChangesNothing() {
        let store = MemoryStore()
        let guardian = LaunchGuard(store: store)
        _ = guardian.launch(now: start)
        _ = guardian.launch(now: start + 60)
        _ = guardian.launch(now: start + 120)
        let crashes = store.values[PrefKey.recentCrashes] as? [Double]
        let marker = store.values[PrefKey.appRunning] as? String
        _ = guardian.safeModeRemaining(now: start + 130)
        _ = guardian.safeModeRemaining(now: start + 700)
        #expect(store.values[PrefKey.recentCrashes] as? [Double] == crashes)
        #expect(store.values[PrefKey.appRunning] as? String == marker)
        // This run's own marker isn't counted as a crash.
        #expect(guardian.safeModeRemaining(now: start + 130) == 530)
    }
}
