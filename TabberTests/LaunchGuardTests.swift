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
}
