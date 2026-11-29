import Darwin

/// The lock file a helper holds (flock) until it exits, so a new Tabber can wait
/// for an earlier helper's restore before taking ⌘⇥. Its place is
/// `ShortcutGuardProtocol.lockURL`, whose folder the caller creates.
nonisolated struct GuardLock {
    /// How `waitForRelease(timeout:)` ended.
    enum Wait: Equatable, Sendable {
        /// No helper holds it (or none did by the end).
        case free
        /// A helper still held it when the time ran out.
        case timedOut
        /// The file couldn't be opened, so there's nothing to wait for.
        case unavailable
    }

    /// The lock file's path.
    var path: String

    /// Tabber's side: waits up to `timeout`, checking every 50 ms, for no helper to
    /// hold the lock. It doesn't keep the lock: the helper it starts takes it.
    func waitForRelease(timeout: Duration) -> Wait {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        defer { close(fd) }
        let clock = ContinuousClock()
        let deadline = clock.now + max(timeout, .zero)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard clock.now < deadline else { return .timedOut }
            usleep(50_000)
        }
        flock(fd, LOCK_UN)
        return .free
    }

    /// How `hold(timeout:)` ended.
    enum Hold: Equatable, Sendable {
        /// The lock is held by this descriptor until it's closed or the process exits.
        case held(fd: Int32)
        /// Another process still held it when the time ran out.
        case timedOut
        /// The file couldn't be opened, or this file system can't lock it: there's no lock to hold.
        case unavailable
    }

    /// The helper's side: tries for the lock until `timeout`, every 50 ms. Bounded, so a helper
    /// behind one that never lets go ends by itself rather than waiting forever.
    func hold(timeout: Duration) -> Hold {
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        let clock = ContinuousClock()
        let deadline = clock.now + max(timeout, .zero)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                close(fd)
                return .unavailable
            }
            guard clock.now < deadline else {
                close(fd)
                return .timedOut
            }
            usleep(50_000)
        }
        return .held(fd: fd)
    }
}
