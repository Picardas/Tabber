import Darwin
import Testing
@testable import Tabber

/// Runs `script` in `/bin/sh` as the helper.
private func shell(_ script: String, timeout: Duration = .seconds(5), limit: Int = 1024) -> HelperRun.Outcome {
    HelperRun.run(path: "/bin/sh", arguments: ["-c", script], timeout: timeout, limit: limit)
}

@Suite struct HelperRunTests {
    @Test func aCleanExitHandsBackItsOutput() {
        #expect(shell("printf abc") == .succeeded(Array("abc".utf8)))
        #expect(shell("true") == .succeeded([]))
    }

    @Test func aNonZeroExitIsAFailure() {
        #expect(shell("printf partial; exit 70") == .failed(status: 70))
    }

    @Test func aSignalIsACrash() {
        #expect(shell("kill -SEGV $$") == .crashed(signal: SIGSEGV))
        #expect(shell("kill -ABRT $$") == .crashed(signal: SIGABRT))
    }

    @Test func aHelperThatHangsIsKilledAtTheTimeout() {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(shell("sleep 30", timeout: .milliseconds(200)) == .timedOut)
        #expect(clock.now - start < .seconds(3))
    }

    @Test func aHelperThatClosesStdoutButKeepsRunningTimesOut() {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(shell("exec >&-; sleep 30", timeout: .milliseconds(200)) == .timedOut)
        // Killed at the deadline, not left to run.
        #expect(clock.now - start < .seconds(3))
    }

    @Test func aHelperThatExitsAfterClosingStdoutIsReapedWithoutWaitingOutTheTimeout() {
        let clock = ContinuousClock()
        let start = clock.now
        #expect(shell("exec >&-; sleep 0.3; exit 4", timeout: .seconds(10)) == .failed(status: 4))
        #expect(clock.now - start < .seconds(5))
    }

    @Test func aHelperThatExitsAtOnceIsReaped() {
        // It may be gone before the exit wait is set up (kevent then says ESRCH): still reaped at once.
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<20 {
            #expect(HelperRun.run(path: "/usr/bin/true", arguments: [], timeout: .seconds(10), limit: 16)
                == .succeeded([]))
        }
        #expect(clock.now - start < .seconds(5))
    }

    @Test func tooMuchOutputEndsIt() {
        #expect(shell("head -c 5000 /dev/zero", limit: 1000) == .tooLarge)
        #expect(shell("head -c 1000 /dev/zero", limit: 1000) == .succeeded([UInt8](repeating: 0, count: 1000)))
    }

    @Test func aMissingHelperDoesNotStart() {
        #expect(HelperRun.run(path: "/nonexistent/helper", arguments: [], timeout: .seconds(1), limit: 16)
            == .notStarted(errno: ENOENT))
    }

    @Test func theHelperGetsNoStdinAndNoOtherDescriptors() {
        var fds: [Int32] = [-1, -1]
        #expect(pipe(&fds) == 0)
        defer { close(fds[0]); close(fds[1]) }
        // stdin is /dev/null (empty at once), and the test's pipe isn't inherited.
        #expect(shell("cat; [ -e /dev/fd/\(fds[1]) ] && echo leaked || echo clean") == .succeeded(Array("clean\n".utf8)))
    }

    @Test func theHelperRunsInItsOwnProcessGroup() {
        // A group's ID is its leader's pid, so the group $$ exists only if the shell leads it:
        // signal 0 to it (no signal sent) succeeds only then. `run` reaps the helper itself,
        // so the parent can't inspect it with getpgid.
        #expect(shell("kill -0 -$$ 2>/dev/null && echo own") == .succeeded(Array("own\n".utf8)))
    }
}

/// `spawn`, as Settings is started: pipes for stdin and stdout, reaped by the caller.
@Suite struct HelperRunSpawnTests {
    /// Waits up to 5 s for `pid` to end, reaping it.
    private func reap(_ pid: pid_t) -> HelperRun.ExitStatus? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if let status = HelperRun.exitStatus(of: pid) { return status }
            usleep(2_000)
        }
        return nil
    }

    @Test func aChildTalksOverItsStdinAndStdout() throws {
        var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
        #expect(pipe(&input) == 0 && pipe(&output) == 0)
        let spawned = HelperRun.spawn(path: "/bin/cat", arguments: [], stdin: input[0], stdout: output[1])
        close(input[0])
        close(output[1])
        guard case let .started(pid) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        let text = Array("hello\n".utf8)
        #expect(text.withUnsafeBytes { write(input[1], $0.baseAddress, $0.count) } == text.count)
        close(input[1])
        var buffer = [UInt8](repeating: 0, count: 64)
        var echoed: [UInt8] = []
        while true {
            let count = buffer.withUnsafeMutableBytes { read(output[0], $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            echoed += buffer[..<count]
        }
        close(output[0])
        #expect(echoed == text)
        #expect(reap(pid) == .exited(0))
    }

    @Test func aChildGetsTheDefaultSignalHandlingAndItsOwnGroup() {
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }
        // Stops itself so the group can be read with getpgid(pid), then, once continued, signals
        // itself. Stopped and not yet reaped, it can't exit or have its pid reused, so the read can't race.
        let script = "kill -STOP $$; kill -TERM $$; sleep 5"
        let spawned = HelperRun.spawn(path: "/bin/sh", arguments: ["-c", script], stdin: nil, stdout: nil)
        guard case let .started(pid) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        var status: Int32 = 0
        var waited: pid_t
        repeat { waited = waitpid(pid, &status, WUNTRACED) } while waited == -1 && errno == EINTR
        // WIFSTOPPED, which Swift doesn't import.
        guard waited == pid, status & 0xff == 0x7f else {
            Issue.record("didn't stop: waitpid \(waited), status \(status)")
            // If waitpid returned the child, it has ended and been reaped, and its pid is free.
            if waited != pid {
                _ = kill(pid, SIGKILL)
                _ = reap(pid)
            }
            return
        }
        // A group leader's group ID is its own pid.
        #expect(getpgid(pid) == pid)
        #expect(kill(pid, SIGCONT) == 0)
        // Ignored here, but not in the child: the signal ends it.
        #expect(reap(pid) == .signaled(SIGTERM))
    }

    @Test func aMissingChildDoesNotStart() {
        #expect(HelperRun.spawn(path: "/nonexistent/app", arguments: [], stdin: nil, stdout: nil) == .failed(errno: ENOENT))
    }

    @Test func aPidThatIsntAChildIsGone() {
        #expect(HelperRun.exitStatus(of: 1) == .gone)
    }

    @Test func spawnOverridesAndRemovesEnvironmentKeys() {
        func runEnv(_ environment: [String: String]) -> String? {
            var output: [Int32] = [-1, -1]
            #expect(pipe(&output) == 0)
            let spawned = HelperRun.spawn(path: "/usr/bin/env", arguments: [], stdin: nil, stdout: output[1],
                                          environment: environment)
            close(output[1])
            guard case let .started(pid) = spawned else {
                close(output[0])
                Issue.record("didn't start: \(spawned)")
                return nil
            }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var bytes: [UInt8] = []
            while true {
                let count = buffer.withUnsafeMutableBytes { read(output[0], $0.baseAddress, $0.count) }
                guard count > 0 else { break }
                bytes += buffer[..<count]
            }
            close(output[0])
            #expect(reap(pid) == .exited(0))
            return String(decoding: bytes, as: UTF8.self)
        }

        // Minimal environment removes every inherited variable except what is explicitly passed.
        #expect(runEnv(["TABBER_ONLY": "custom"]) == "TABBER_ONLY=custom\n")

        // Overriding an inherited key and removing another from HelperRun.environment.
        var env = HelperRun.environment
        let removedKey = env.keys.first { $0 != "PATH" }
        if let removedKey { env.removeValue(forKey: removedKey) }
        env["PATH"] = "/tabber/override"
        env["TABBER_EXTRA"] = "added"
        if let text = runEnv(env) {
            let lines = Set(text.split(separator: "\n").map(String.init))
            #expect(lines.contains("PATH=/tabber/override"))
            #expect(lines.contains("TABBER_EXTRA=added"))
            if let removedKey {
                #expect(!lines.contains { $0.hasPrefix("\(removedKey)=") })
            }
        }
    }
}

/// `spawnPiped` and `ChildProcess`: atomic pipe setup (`FD_CLOEXEC`, `F_SETNOSIGPIPE`) and
/// race-free reaping/signaling.
@Suite struct HelperRunPipedSpawnTests {
    /// Waits up to 5 s for `process` to end, reaping it once.
    private func reap(_ process: HelperRun.ChildProcess) -> HelperRun.ExitStatus? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if let status = process.reapNow() { return status }
            usleep(2_000)
        }
        return nil
    }

    @Test func spawnPipedSetsPipeFlagsAndTalksOverStdinAndStdout() {
        let spawned = HelperRun.spawnPiped(path: "/bin/cat", arguments: [])
        guard case let .started(child) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        let process = HelperRun.ChildProcess(pid: child.pid)
        var writeOpen = true, readOpen = true
        defer {
            if writeOpen { close(child.writeFD) }
            if readOpen { close(child.readFD) }
            _ = process.kill(SIGKILL)
            _ = reap(process)
        }

        #expect((fcntl(child.writeFD, F_GETFD) & FD_CLOEXEC) != 0)
        #expect((fcntl(child.readFD, F_GETFD) & FD_CLOEXEC) != 0)
        #expect(fcntl(child.writeFD, F_GETNOSIGPIPE) == 1)

        let text = Array("hello\n".utf8)
        #expect(text.withUnsafeBytes { write(child.writeFD, $0.baseAddress, $0.count) } == text.count)
        close(child.writeFD)
        writeOpen = false

        var buffer = [UInt8](repeating: 0, count: 64)
        var echoed: [UInt8] = []
        while true {
            let count = buffer.withUnsafeMutableBytes { read(child.readFD, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            echoed += buffer[..<count]
        }
        close(child.readFD)
        readOpen = false

        #expect(echoed == text)
        #expect(reap(process) == .exited(0))
        // Once reaped, neither reapNow nor kill touches the pid again.
        #expect(process.reapNow() == .gone)
        #expect(!process.kill(SIGKILL))
    }

    @Test func spawnPipedMissingChildFailsWithENOENT() {
        #expect(HelperRun.spawnPiped(path: "/nonexistent/app", arguments: []) == .failed(errno: ENOENT))
    }

    @Test func childProcessKillsRunningChildAndDoesNotSignalAfterReap() {
        let spawned = HelperRun.spawnPiped(path: "/bin/cat", arguments: [])
        guard case let .started(child) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        defer {
            close(child.writeFD)
            close(child.readFD)
        }
        let process = HelperRun.ChildProcess(pid: child.pid)
        #expect(process.reapNow() == nil)
        #expect(process.kill(SIGKILL))
        #expect(reap(process) == .signaled(SIGKILL))
        #expect(!process.kill(SIGKILL))
        #expect(process.reapNow() == .gone)
    }

    @Test func spawnPipedWriteToDeadChildReturnsEPIPEWithoutSIGPIPE() {
        let spawned = HelperRun.spawnPiped(path: "/bin/cat", arguments: [])
        guard case let .started(child) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        defer {
            close(child.writeFD)
            close(child.readFD)
        }
        let process = HelperRun.ChildProcess(pid: child.pid)
        #expect(process.kill(SIGKILL))
        #expect(reap(process) == .signaled(SIGKILL))

        var byte: UInt8 = 0x41
        let written = write(child.writeFD, &byte, 1)
        #expect(written == -1)
        #expect(errno == EPIPE)
    }

    @Test func spawnPipedForwardsEnvironmentOverrideAndRemoval() {
        let spawned = HelperRun.spawnPiped(path: "/usr/bin/env", arguments: [],
                                           environment: ["TABBER_PIPED": "1"])
        guard case let .started(child) = spawned else {
            Issue.record("didn't start: \(spawned)")
            return
        }
        close(child.writeFD)
        var buffer = [UInt8](repeating: 0, count: 256)
        var bytes: [UInt8] = []
        while true {
            let count = buffer.withUnsafeMutableBytes { read(child.readFD, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            bytes += buffer[..<count]
        }
        close(child.readFD)
        let process = HelperRun.ChildProcess(pid: child.pid)
        #expect(reap(process) == .exited(0))
        #expect(String(decoding: bytes, as: UTF8.self) == "TABBER_PIPED=1\n")
    }
}
