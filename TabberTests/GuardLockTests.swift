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

    @Test func aHeldLockMakesTheWaitTimeOutThenGoAhead() {
        Self.withLock { lock in
            let held = lock.hold()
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
            let held = lock.hold()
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
        #expect(lock.hold() == -1)
    }
}
