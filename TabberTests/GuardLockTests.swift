import Darwin
import Dispatch
import Foundation
import Testing
@testable import Tabber

@Suite struct GuardLockTests {
    private static func withLock(_ body: (GuardLock) -> Void) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabberTests.\(UUID().uuidString).lock").path
        defer { unlink(path) }
        body(GuardLock(path: path))
    }

    @Test func aFreeLockIsFreeAtOnce() {
        Self.withLock { lock in
            let start = ContinuousClock.now
            #expect(lock.waitForRelease(timeout: .seconds(1)) == .free)
            #expect(ContinuousClock.now - start < .milliseconds(500))
        }
    }

    /// The lock held now, as a helper holds it; -1 if it couldn't be.
    private static func holdNow(_ lock: GuardLock) -> Int32 {
        guard case let .held(fd) = lock.hold(timeout: .zero) else { return -1 }
        return fd
    }

    @Test func aHeldLockMakesTheWaitTimeOutThenGoAhead() {
        Self.withLock { lock in
            let held = Self.holdNow(lock)
            #expect(held >= 0)
            let start = ContinuousClock.now
            #expect(lock.waitForRelease(timeout: .milliseconds(200)) == .timedOut)
            #expect(ContinuousClock.now - start >= .milliseconds(200))
            close(held)
            #expect(lock.waitForRelease(timeout: .milliseconds(200)) == .free)
        }
    }

    @Test func aLockReleasedDuringTheWaitIsFree() {
        Self.withLock { lock in
            let held = Self.holdNow(lock)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { close(held) }
            #expect(lock.waitForRelease(timeout: .seconds(2)) == .free)
        }
    }

    @Test func waitingDoesNotKeepTheLock() {
        Self.withLock { lock in
            #expect(lock.waitForRelease(timeout: .seconds(1)) == .free)
            let fd = open(lock.path, O_RDWR | O_CLOEXEC)
            defer { close(fd) }
            #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        }
    }

    @Test func aFileThatCannotBeOpenedIsNothingToWaitFor() {
        let lock = GuardLock(path: "/nonexistent-\(UUID().uuidString)/TabberGuard.lock")
        #expect(lock.waitForRelease(timeout: .seconds(1)) == .unavailable)
        #expect(lock.hold(timeout: .seconds(1)) == .unavailable)
    }

    @Test func holdingAFreeLockSucceedsAtOnce() {
        Self.withLock { lock in
            let start = ContinuousClock.now
            let held = Self.holdNow(lock)
            defer { close(held) }
            #expect(held >= 0)
            #expect(ContinuousClock.now - start < .milliseconds(500))
            #expect(lock.waitForRelease(timeout: .zero) == .timedOut)
        }
    }

    @Test func holdingALockHeldElsewhereGivesUpAfterTheTimeout() {
        Self.withLock { lock in
            let held = Self.holdNow(lock)
            defer { close(held) }
            let start = ContinuousClock.now
            #expect(lock.hold(timeout: .milliseconds(200)) == .timedOut)
            let waited = ContinuousClock.now - start
            #expect(waited >= .milliseconds(200))
            #expect(waited < .milliseconds(700))
        }
    }

    @Test func holdingALockReleasedDuringTheWaitSucceeds() {
        Self.withLock { lock in
            let held = Self.holdNow(lock)
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) { close(held) }
            guard case let .held(fd) = lock.hold(timeout: .seconds(2)) else {
                Issue.record("The lock wasn't taken once it was released")
                return
            }
            close(fd)
        }
    }

    @Test func aHoldThatTimedOutKeepsNothing() {
        Self.withLock { lock in
            let held = Self.holdNow(lock)
            #expect(lock.hold(timeout: .zero) == .timedOut)
            close(held)
            #expect(lock.waitForRelease(timeout: .zero) == .free)
        }
    }
}
