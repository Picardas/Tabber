import Darwin

/// The two ends of `ShortcutGuardProtocol`'s pipe, kept to libSystem so the helper
/// stays small and the handshake can be tested on real pipes. The helper's restore
/// is always passed in: the tests give a stand-in, TabberGuard the real hot-key call.
nonisolated extension ShortcutGuardProtocol {
    /// Tabber's end: whether the helper says it's ready within `timeout` (whole milliseconds,
    /// as `poll` takes). Anything but `ready` (another byte, the pipe closing, nothing in
    /// time) is not. A signal cuts `poll` short, so it waits again for the time that's left.
    static func readReady(fd: Int32, timeout: Duration) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + max(timeout, .zero)
        var left = Int32(clamping: max(timeout, .zero).wholeMilliseconds)
        while true {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let result = poll(&poller, 1, left)
            if result == 1 { break }
            guard result == -1, errno == EINTR, left > 0 else { return false }
            left = Int32(clamping: max(deadline - clock.now, .zero).wholeMilliseconds)
        }
        var byte: UInt8 = 0
        var count: Int
        repeat { count = read(fd, &byte, 1) } while count == -1 && errno == EINTR
        return count == 1 && byte == ready
    }

    /// The helper's end: reads `input` until Tabber says it's quitting or goes away,
    /// and returns what was done. `restore` runs exactly once, and only when Tabber
    /// went away without saying so, receiving whether symbolic hot key 27 is armed.
    static func serve(input: Int32, restore: (_ windowCycleArmed: Bool) -> Void) -> Action {
        var windowCycleArmed = false
        var byte: UInt8 = 0
        while true {
            let count = read(input, &byte, 1)
            switch action(count: count, byte: count == 1 ? byte : nil, errno: errno) {
            case .keepWaiting:
                continue
            case .armWindowCycle:
                windowCycleArmed = true
            case .disarmWindowCycle:
                windowCycleArmed = false
            case .exit:
                return .exit
            case .restoreAndExit:
                restore(windowCycleArmed)
                return .restoreAndExit
            }
        }
    }

    /// Convenience overload for callers that do not track symbolic hot key 27.
    static func serve(input: Int32, restore: () -> Void) -> Action {
        serve(input: input) { _ in restore() }
    }
}
