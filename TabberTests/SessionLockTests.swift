import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct SessionLockTests {
    private let console = kCGSessionOnConsoleKey as String

    @Test func unknownCountsAsUnlocked() {
        #expect(!SessionLock.isBlocked(nil))
        #expect(!SessionLock.isBlocked([:]))
        #expect(!SessionLock.isBlocked([SessionLock.screenIsLockedKey: false, console: true]))
        // A value of another type is ignored rather than trusted.
        #expect(!SessionLock.isBlocked([SessionLock.screenIsLockedKey: "1", console: "0"]))
    }

    @Test func lockedBlocks() {
        #expect(SessionLock.isBlocked([SessionLock.screenIsLockedKey: kCFBooleanTrue as Any]))
        #expect(SessionLock.isBlocked([SessionLock.screenIsLockedKey: NSNumber(value: 1), console: true]))
    }

    // Off the console (a Screen Sharing login) isn't locked: ⌘⇥ must keep working there.
    @Test func offTheConsoleIsNotBlocked() {
        #expect(!SessionLock.isBlocked([console: kCFBooleanFalse as Any]))
    }

    @Test func tracksScreenLockAndUnlock() {
        var lock = SessionLock()
        #expect(!lock.screenLocked && !lock.sessionInactive)
        #expect(!lock.isBlocked(session: nil))

        lock.note(.screenLocked)
        #expect(lock.screenLocked)
        // Blocked even when the session dictionary lacks or reports false for the undocumented key.
        #expect(lock.isBlocked(session: nil))
        #expect(lock.isBlocked(session: [SessionLock.screenIsLockedKey: false]))

        lock.note(.screenUnlocked)
        #expect(!lock.screenLocked)
        #expect(!lock.isBlocked(session: nil))
        // Still falls back to the dictionary check before a notification arrives.
        #expect(lock.isBlocked(session: [SessionLock.screenIsLockedKey: kCFBooleanTrue as Any]))
    }

    @Test func tracksSessionResignAndBecomeActiveIndependently() {
        var lock = SessionLock()
        lock.note(.sessionResigned)
        #expect(lock.sessionInactive)
        #expect(lock.isBlocked(session: [:]))

        // Both active at once: unlocking the screen alone must not unblock an inactive session.
        lock.note(.screenLocked)
        #expect(lock.screenLocked && lock.sessionInactive)
        lock.note(.screenUnlocked)
        #expect(!lock.screenLocked && lock.sessionInactive)
        #expect(lock.isBlocked(session: nil))

        // Becoming active while screen is still locked stays blocked.
        lock.note(.screenLocked)
        lock.note(.sessionBecameActive)
        #expect(lock.screenLocked && !lock.sessionInactive)
        #expect(lock.isBlocked(session: nil))

        // Only once both clear does it unblock.
        lock.note(.screenUnlocked)
        #expect(!lock.screenLocked && !lock.sessionInactive)
        #expect(!lock.isBlocked(session: nil))
    }

    @Test func reconcilingClearsStaleScreenLockOnlyOnExplicitFalseAndKeepsSessionInactive() {
        var lock = SessionLock()
        lock.note(.screenLocked)

        // Missing or unreadable dictionary values must not clear the screen-lock latch.
        let blockedNil = lock.isBlockedReconciling(session: nil)
        #expect(blockedNil && lock.screenLocked)
        let blockedEmpty = lock.isBlockedReconciling(session: [:])
        #expect(blockedEmpty && lock.screenLocked)
        let blockedString = lock.isBlockedReconciling(session: [SessionLock.screenIsLockedKey: "0"])
        #expect(blockedString && lock.screenLocked)
        let blockedTrue = lock.isBlockedReconciling(session: [SessionLock.screenIsLockedKey: true])
        #expect(blockedTrue && lock.screenLocked)

        // Explicit false clears screenLocked.
        let blockedFalse = lock.isBlockedReconciling(session: [SessionLock.screenIsLockedKey: kCFBooleanFalse as Any])
        #expect(!blockedFalse)
        #expect(!lock.screenLocked)

        // An inactive session stays blocked even when screen lock reconciles to false.
        lock.note(.screenLocked)
        lock.note(.sessionResigned)
        let blockedInactive = lock.isBlockedReconciling(session: [SessionLock.screenIsLockedKey: false])
        #expect(blockedInactive)
        #expect(!lock.screenLocked && lock.sessionInactive)
    }
}
