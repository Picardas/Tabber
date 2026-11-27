import Foundation
import Testing
@testable import Tabber

/// A real pipe, closed end by end as a test lets go of it.
private nonisolated final class TestPipe {
    var read: Int32
    var write: Int32

    init() {
        var fds: [Int32] = [-1, -1]
        precondition(pipe(&fds) == 0)
        (read, write) = (fds[0], fds[1])
        // A test writing to a closed pipe must fail, not end the test run.
        _ = fcntl(write, F_SETNOSIGPIPE, 1)
    }

    func send(_ bytes: [UInt8]) {
        #expect(bytes.withUnsafeBytes { Darwin.write(write, $0.baseAddress, $0.count) } == bytes.count)
    }

    func closeWrite() {
        if write >= 0 { close(write) }
        write = -1
    }

    deinit {
        if read >= 0 { close(read) }
        closeWrite()
    }
}

/// Counts the restores TabberGuard would have done; ⌘⇥ itself is never touched.
private final class RestoreCounter {
    var count = 0
}

@Suite struct ShortcutGuardReadyTests {
    @Test func readyIsReady() {
        let pipe = TestPipe()
        pipe.send([ShortcutGuardProtocol.ready])
        #expect(ShortcutGuardProtocol.readReady(fd: pipe.read, timeout: .milliseconds(500)))
    }

    @Test func anyOtherByteIsNotReady() {
        let pipe = TestPipe()
        pipe.send([0x41])
        #expect(!ShortcutGuardProtocol.readReady(fd: pipe.read, timeout: .milliseconds(500)))
    }

    @Test func nothingInTimeIsNotReady() {
        let pipe = TestPipe()
        let start = ContinuousClock.now
        #expect(!ShortcutGuardProtocol.readReady(fd: pipe.read, timeout: .milliseconds(50)))
        #expect(ContinuousClock.now - start >= .milliseconds(45))
    }

    @Test func aHelperThatClosedItsEndIsNotReady() {
        let pipe = TestPipe()
        pipe.closeWrite()
        #expect(!ShortcutGuardProtocol.readReady(fd: pipe.read, timeout: .milliseconds(500)))
    }

    @Test func readyArrivingLateButInTimeIsReady() {
        let pipe = TestPipe()
        let write = pipe.write
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
            var byte = ShortcutGuardProtocol.ready
            _ = Darwin.write(write, &byte, 1)
        }
        #expect(ShortcutGuardProtocol.readReady(fd: pipe.read, timeout: .milliseconds(1000)))
    }
}

@Suite struct ShortcutGuardServeTests {
    @Test func aCleanQuitExitsWithoutRestoring() {
        let pipe = TestPipe(), restores = RestoreCounter()
        pipe.send([ShortcutGuardProtocol.cleanQuit])
        #expect(ShortcutGuardProtocol.serve(input: pipe.read) { restores.count += 1 } == .exit)
        #expect(restores.count == 0)
    }

    @Test func thePipeClosingRestoresExactlyOnce() {
        let pipe = TestPipe(), restores = RestoreCounter()
        pipe.closeWrite()
        #expect(ShortcutGuardProtocol.serve(input: pipe.read) { restores.count += 1 } == .restoreAndExit)
        #expect(restores.count == 1)
    }

    @Test func otherBytesAreIgnoredUntilTheQuit() {
        let pipe = TestPipe(), restores = RestoreCounter()
        pipe.send([0x00, 0x41, ShortcutGuardProtocol.ready, 0xFF, ShortcutGuardProtocol.cleanQuit])
        pipe.closeWrite()
        #expect(ShortcutGuardProtocol.serve(input: pipe.read) { restores.count += 1 } == .exit)
        #expect(restores.count == 0)
    }

    @Test func otherBytesThenTheEndStillRestoreOnce() {
        let pipe = TestPipe(), restores = RestoreCounter()
        pipe.send([0x41, ShortcutGuardProtocol.ready])
        pipe.closeWrite()
        #expect(ShortcutGuardProtocol.serve(input: pipe.read) { restores.count += 1 } == .restoreAndExit)
        #expect(restores.count == 1)
    }

    @Test func aPipeThatCannotBeReadRestores() {
        let restores = RestoreCounter()
        #expect(ShortcutGuardProtocol.serve(input: -1) { restores.count += 1 } == .restoreAndExit)
        #expect(restores.count == 1)
    }
}
