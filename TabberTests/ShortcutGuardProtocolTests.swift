import Darwin
import Dispatch
import Foundation
import Testing
@testable import Tabber

private nonisolated func ignoreSignal(_: Int32) {}

@Suite struct ShortcutGuardProtocolTests {
    @Test func theHelpersLockWaitEndsBeforeTabbersReadyWait() {
        #expect(ShortcutGuardProtocol.helperLockWait > .zero)
        #expect(ShortcutGuardProtocol.helperLockWait < GuardSupervisor.defaultReadyWait)
    }

    @Test func aCleanQuitEndsTheHelperWithoutRestoring() {
        #expect(ShortcutGuardProtocol.action(count: 1, byte: ShortcutGuardProtocol.cleanQuit) == .exit)
    }

    @Test func armAndDisarmWindowCycleBytesProduceTheirActions() {
        #expect(ShortcutGuardProtocol.action(count: 1, byte: ShortcutGuardProtocol.armWindowCycle) == .armWindowCycle)
        #expect(ShortcutGuardProtocol.action(count: 1, byte: ShortcutGuardProtocol.disarmWindowCycle) == .disarmWindowCycle)
        let bytes: Set<UInt8> = [
            ShortcutGuardProtocol.ready,
            ShortcutGuardProtocol.cleanQuit,
            ShortcutGuardProtocol.armWindowCycle,
            ShortcutGuardProtocol.disarmWindowCycle,
        ]
        #expect(bytes.count == 4)
    }

    @Test func thePipeClosingMeansTabberDiedSoItRestores() {
        #expect(ShortcutGuardProtocol.action(count: 0, byte: nil) == .restoreAndExit)
        #expect(ShortcutGuardProtocol.action(count: -1, byte: nil, errno: EBADF) == .restoreAndExit)
    }

    @Test func anythingElseIsIgnored() {
        #expect(ShortcutGuardProtocol.action(count: 1, byte: 0x41) == .keepWaiting)
        #expect(ShortcutGuardProtocol.action(count: -1, byte: nil, errno: EINTR) == .keepWaiting)
    }

    @Test func itRestoresTheSameHotKeysTabberTakes() {
        #expect(ShortcutGuardProtocol.hotKeyIDs == NativeSwitcherLedger.hotKeyIDs)
        #expect(ShortcutGuardProtocol.windowCycleHotKeyID == WindowCycleHotKeyLedger.hotKeyID)
        #expect(ShortcutGuardProtocol.windowCycleHotKeyID == 27)
    }

    @Test func servePassesWindowCycleArmedStateToRestoreOnEOF() {
        func runServe(bytes: [UInt8]) -> (action: ShortcutGuardProtocol.Action, armedStates: [Bool]) {
            var fds: [Int32] = [-1, -1]
            precondition(pipe(&fds) == 0)
            defer {
                if fds[0] >= 0 { close(fds[0]) }
                if fds[1] >= 0 { close(fds[1]) }
            }
            if !bytes.isEmpty {
                _ = bytes.withUnsafeBytes { Darwin.write(fds[1], $0.baseAddress, $0.count) }
            }
            close(fds[1])
            fds[1] = -1
            var armedStates: [Bool] = []
            let action = ShortcutGuardProtocol.serve(input: fds[0]) { armed in
                armedStates.append(armed)
            }
            return (action, armedStates)
        }

        let unarmedEOF = runServe(bytes: [])
        #expect(unarmedEOF.action == .restoreAndExit)
        #expect(unarmedEOF.armedStates == [false])

        let armedEOF = runServe(bytes: [ShortcutGuardProtocol.armWindowCycle])
        #expect(armedEOF.action == .restoreAndExit)
        #expect(armedEOF.armedStates == [true])

        let armedThenDisarmedEOF = runServe(bytes: [
            ShortcutGuardProtocol.armWindowCycle,
            ShortcutGuardProtocol.disarmWindowCycle,
        ])
        #expect(armedThenDisarmedEOF.action == .restoreAndExit)
        #expect(armedThenDisarmedEOF.armedStates == [false])

        let armedThenCleanQuit = runServe(bytes: [
            ShortcutGuardProtocol.armWindowCycle,
            ShortcutGuardProtocol.cleanQuit,
        ])
        #expect(armedThenCleanQuit.action == .exit)
        #expect(armedThenCleanQuit.armedStates.isEmpty)
    }

    @Test func readReadyAcceptsReadyByteAndRejectsEOFUnexpectedByteTimeoutAndError() {
        func withPipe(_ body: (_ readFD: Int32, _ writeFD: Int32) -> Void) {
            var fds: [Int32] = [-1, -1]
            precondition(pipe(&fds) == 0)
            defer {
                if fds[0] >= 0 { close(fds[0]) }
                if fds[1] >= 0 { close(fds[1]) }
            }
            body(fds[0], fds[1])
        }

        // Ready byte succeeds.
        withPipe { readFD, writeFD in
            var byte = ShortcutGuardProtocol.ready
            #expect(Darwin.write(writeFD, &byte, 1) == 1)
            #expect(ShortcutGuardProtocol.readReady(fd: readFD, timeout: .milliseconds(100)))
        }

        // Unexpected byte fails.
        withPipe { readFD, writeFD in
            var byte = ShortcutGuardProtocol.cleanQuit
            #expect(Darwin.write(writeFD, &byte, 1) == 1)
            #expect(!ShortcutGuardProtocol.readReady(fd: readFD, timeout: .milliseconds(100)))
        }

        // EOF (write end closed with no bytes) fails.
        withPipe { readFD, writeFD in
            close(writeFD)
            #expect(!ShortcutGuardProtocol.readReady(fd: readFD, timeout: .milliseconds(100)))
        }

        // Timeout with no data written fails.
        withPipe { readFD, _ in
            #expect(!ShortcutGuardProtocol.readReady(fd: readFD, timeout: .milliseconds(10)))
        }

        // Invalid and closed descriptors fail.
        #expect(!ShortcutGuardProtocol.readReady(fd: -1, timeout: .milliseconds(10)))
        var closedFDs: [Int32] = [-1, -1]
        precondition(pipe(&closedFDs) == 0)
        close(closedFDs[0])
        close(closedFDs[1])
        #expect(!ShortcutGuardProtocol.readReady(fd: closedFDs[0], timeout: .milliseconds(10)))
    }

    @Test func readReadyRetriesAfterEINTRAndReturnsTrueWhenReadyArrives() {
        var fds: [Int32] = [-1, -1]
        precondition(pipe(&fds) == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }

        var action = sigaction()
        action.__sigaction_u.__sa_handler = ignoreSignal
        action.sa_flags = 0
        sigemptyset(&action.sa_mask)
        var previous = sigaction()
        precondition(sigaction(SIGUSR1, &action, &previous) == 0)
        defer { _ = sigaction(SIGUSR1, &previous, nil) }

        let target = UInt(bitPattern: pthread_self())
        let writeFD = fds[1]
        DispatchQueue.global().async {
            usleep(15_000)
            if let thread = pthread_t(bitPattern: target) {
                _ = pthread_kill(thread, SIGUSR1)
            }
            usleep(25_000)
            var ready = ShortcutGuardProtocol.ready
            _ = Darwin.write(writeFD, &ready, 1)
        }

        #expect(ShortcutGuardProtocol.readReady(fd: fds[0], timeout: .milliseconds(500)))
    }
}
