import Foundation
import Synchronization

/// Runs a short-lived helper to the end and collects its stdout, within a time
/// limit and a size cap (`run`), or starts one that keeps running (`spawn`).
/// libSystem calls (and Foundation only for the environment), so it's tested on
/// real processes.
///
/// `run`'s helper gets `/dev/null` for stdin and stderr, a pipe for stdout, and no
/// other descriptor (`POSIX_SPAWN_CLOEXEC_DEFAULT`). Every helper runs in its own
/// process group, so a signal sent to Tabber's group (Control-C in a terminal) can't
/// look like a crash, with default signal handling (Tabber ignores some signals,
/// which a child would otherwise inherit) and nothing blocked.
/// `run` blocks: call it off the main thread.
nonisolated enum HelperRun {
    /// How a run ended.
    enum Outcome: Equatable, Sendable {
        /// Exited 0; everything it wrote.
        case succeeded([UInt8])
        /// Exited with a non-zero status.
        case failed(status: Int32)
        /// Ended by a signal this code didn't send.
        case crashed(signal: Int32)
        /// Not finished within the time limit; it was killed.
        case timedOut
        /// Wrote more than the cap; it was killed.
        case tooLarge
        /// `pipe` or `posix_spawn` failed with this error.
        case notStarted(errno: Int32)
    }

    /// How `spawn` went.
    enum Spawn: Equatable, Sendable {
        case started(pid_t)
        /// `posix_spawn` failed with this error.
        case failed(errno: Int32)
    }

    /// A started child with pipes connected to its stdin (`writeFD`) and stdout (`readFD`).
    /// Both descriptors have `FD_CLOEXEC` set, and `writeFD` has `F_SETNOSIGPIPE` set.
    struct PipedChild: Equatable, Sendable {
        let pid: pid_t
        let writeFD: Int32
        let readFD: Int32
    }

    /// How `spawnPiped` went.
    enum PipedSpawn: Equatable, Sendable {
        case started(PipedChild)
        /// `pipe`, `fcntl`, or `posix_spawn` failed with this error.
        case failed(errno: Int32)
    }

    /// Tracks a spawned child so `kill` can never race after `waitpid` has reaped its pid
    /// (when the OS could reuse that pid for an unrelated process).
    final class ChildProcess: Sendable {
        let pid: pid_t
        private let reaped = Mutex(false)

        init(pid: pid_t) {
            self.pid = pid
        }

        /// Reaps the child without blocking if it has ended; nil while it still runs.
        /// Once reaped, later calls return `.gone` without calling `waitpid` again.
        func reapNow() -> ExitStatus? {
            reaped.withLock { isReaped -> ExitStatus? in
                guard !isReaped else { return .gone }
                guard let status = HelperRun.exitStatus(of: pid) else { return nil }
                isReaped = true
                return status
            }
        }

        /// Sends `signal` to the child if it has not yet been reaped.
        /// Returns true when `kill(2)` succeeded.
        @discardableResult
        func kill(_ signal: Int32 = SIGKILL) -> Bool {
            reaped.withLock { isReaped -> Bool in
                guard !isReaped else { return false }
                return Darwin.kill(pid, signal) == 0
            }
        }
    }

    /// How a child ended, once reaped (`exitStatus(of:)`).
    enum ExitStatus: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)
        /// Reaped elsewhere, or never a child.
        case gone
    }

    /// How long a killed helper is given to be reaped.
    static let reapWait: Duration = .seconds(2)

    /// Tabber's current environment, as `Process` passes it.
    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// Starts `path` with `arguments` and `environment` and returns at once. Its stdin and
    /// stdout are `stdin` and `stdout` (`/dev/null` for nil), its stderr `/dev/null`; no
    /// other descriptor is inherited. The caller reaps it (`exitStatus(of:)`).
    static func spawn(path: String, arguments: [String], stdin: Int32?, stdout: Int32?,
                      environment: [String: String] = environment) -> Spawn {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let stdin {
            posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        if let stdout {
            posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = sigset_t(), noSignal = sigset_t()
        sigfillset(&everySignal)
        sigemptyset(&noSignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        posix_spawnattr_setsigmask(&attributes, &noSignal)

        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for string in argv + envp { free(string) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        return spawned == 0 ? .started(pid) : .failed(errno: spawned)
    }

    /// Starts `path` with `arguments` and `environment`, connected to new pipes for its
    /// stdin and stdout, and returns at once. Sets `FD_CLOEXEC` on every pipe descriptor
    /// and `F_SETNOSIGPIPE` on the parent's write end before spawning, failing closed
    /// (closing all descriptors without spawning) if any step fails.
    static func spawnPiped(path: String, arguments: [String],
                           environment: [String: String] = environment) -> PipedSpawn {
        var toChild: [Int32] = [-1, -1]
        guard pipe(&toChild) == 0 else { return .failed(errno: errno) }
        var fromChild: [Int32] = [-1, -1]
        guard pipe(&fromChild) == 0 else {
            let code = errno
            close(toChild[0])
            close(toChild[1])
            return .failed(errno: code)
        }
        let childRead = toChild[0], parentWrite = toChild[1]
        let parentRead = fromChild[0], childWrite = fromChild[1]

        // Close-on-exec on every pipe descriptor (so concurrent spawns cannot inherit them;
        // `posix_spawn_file_actions_adddup2` clears CLOEXEC on the child's stdin/stdout),
        // and no SIGPIPE when writing to a child that has already ended.
        guard fcntl(childRead, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(parentWrite, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(parentRead, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(childWrite, F_SETFD, FD_CLOEXEC) != -1,
              fcntl(parentWrite, F_SETNOSIGPIPE, 1) != -1
        else {
            let code = errno
            close(childRead)
            close(parentWrite)
            close(parentRead)
            close(childWrite)
            return .failed(errno: code)
        }

        let spawned = spawn(path: path, arguments: arguments, stdin: childRead, stdout: childWrite,
                            environment: environment)
        close(childRead)
        close(childWrite)
        switch spawned {
        case let .started(pid):
            return .started(PipedChild(pid: pid, writeFD: parentWrite, readFD: parentRead))
        case let .failed(code):
            close(parentWrite)
            close(parentRead)
            return .failed(errno: code)
        }
    }

    /// The status if `pid` has ended, reaping it, without waiting; nil while it runs.
    static func exitStatus(of pid: pid_t) -> ExitStatus? {
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, WNOHANG) } while result == -1 && errno == EINTR
        if result == -1 { return .gone }
        guard result == pid else { return nil }
        // WIFEXITED / WEXITSTATUS / WTERMSIG, which Swift doesn't import.
        let low = status & 0x7f
        return low == 0 ? .exited((status >> 8) & 0xff) : .signaled(low)
    }

    /// Runs `path` with `arguments` and waits, at most `timeout` in all, for it to
    /// close stdout and exit. More than `limit` bytes on stdout ends it at once.
    static func run(path: String, arguments: [String], timeout: Duration, limit: Int) -> Outcome {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return .notStarted(errno: errno) }
        let (readEnd, writeEnd) = (fds[0], fds[1])
        defer { close(readEnd) }

        let spawned = spawn(path: path, arguments: arguments, stdin: nil, stdout: writeEnd)
        // The helper's end belongs to it now; EOF comes once it closes its copy.
        close(writeEnd)
        let pid: pid_t
        switch spawned {
        case let .started(started): pid = started
        case let .failed(code): return .notStarted(errno: code)
        }

        let clock = ContinuousClock()
        let deadline = clock.now + max(timeout, .zero)
        switch read(readEnd, until: deadline, limit: limit, clock: clock) {
        case .output(let output):
            return waitForExit(pid, until: deadline, output: output, clock: clock)
        case .timedOut:
            kill(pid, clock: clock)
            return .timedOut
        case .tooLarge:
            kill(pid, clock: clock)
            return .tooLarge
        }
    }

    // MARK: - Private

    private enum Read {
        case output([UInt8])
        case timedOut
        case tooLarge
    }

    /// Reads until EOF. A read error counts as EOF: the exit status decides.
    private static func read(_ fd: Int32, until deadline: ContinuousClock.Instant, limit: Int,
                             clock: ContinuousClock) -> Read {
        var output: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let left = deadline - clock.now
            guard left > .zero else { return .timedOut }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&poller, 1, Int32(clamping: max(left.wholeMilliseconds, 1)))
            if ready == 0 || (ready == -1 && errno == EINTR) { continue }
            guard ready == 1 else { return .output(output) }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == -1, errno == EINTR || errno == EAGAIN { continue }
            guard count > 0 else { return .output(output) }
            guard output.count + count <= limit else { return .tooLarge }
            output.append(contentsOf: buffer[..<count])
        }
    }

    /// After EOF: the exit status, if it comes by the deadline. Waits for the exit itself
    /// (`kqueue`'s `NOTE_EXIT`, with the time left as its timeout) rather than polling; `waitpid`
    /// is asked first and after every wake, so a helper that exited before the wait was set up
    /// (`kevent` then says `ESRCH`) is reaped at once. If the wait can't be set up, or once its
    /// one-shot event has fired, it falls back to looking every 5 ms, as before.
    private static func waitForExit(_ pid: pid_t, until deadline: ContinuousClock.Instant, output: [UInt8],
                                    clock: ContinuousClock) -> Outcome {
        let queue = kqueue()
        defer { if queue >= 0 { close(queue) } }
        var waiting = false
        if queue >= 0 {
            var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                                fflags: NOTE_EXIT, data: 0, udata: nil)
            waiting = kevent(queue, &change, 1, nil, 0, nil) == 0
        }
        while true {
            if let status = exitStatus(of: pid) {
                switch status {
                case .exited(0): return .succeeded(output)
                case .exited(let code): return .failed(status: code)
                case .signaled(let signal): return .crashed(signal: signal)
                case .gone: return .failed(status: -1)
                }
            }
            let left = deadline - clock.now
            guard left > .zero else {
                kill(pid, clock: clock)
                return .timedOut
            }
            guard waiting else {
                _ = poll(nil, 0, 5)
                continue
            }
            var timeout = timespec(tv_sec: Int(left.components.seconds),
                                   tv_nsec: Int(left.components.attoseconds / 1_000_000_000))
            var event = kevent()
            let woke = kevent(queue, nil, 0, &event, 1, &timeout)
            // The exit fired (the event is one-shot) or the wait failed: look every 5 ms from here.
            // A timeout or an interruption just goes round again.
            if woke == 1 || (woke == -1 && errno != EINTR) { waiting = false }
        }
    }

    /// Ends `pid` (it's stateless, so at once) and reaps it, waiting up to `reapWait`.
    private static func kill(_ pid: pid_t, clock: ContinuousClock) {
        _ = Darwin.kill(pid, SIGKILL)
        let deadline = clock.now + reapWait
        while exitStatus(of: pid) == nil, clock.now < deadline { _ = poll(nil, 0, 5) }
    }
}
