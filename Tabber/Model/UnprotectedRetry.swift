/// When Tabber tries again to take ⌘⇥ after TabberGuard didn't start
/// (`ShortcutStatus.unprotected`): soon at first, then less often, and once it
/// has given up it says so by opening Settings, once. Settings' Try Again starts
/// it over.
nonisolated struct UnprotectedRetry: Equatable, Sendable {
    /// Seconds before each retry: about a minute in all, enough for a slow login.
    static let delays: [Double] = [2, 4, 8, 16, 32]

    /// What to do after a failed start.
    enum Step: Equatable, Sendable {
        case retry(after: Double)
        /// The retries are used up: open Settings.
        case tellUser
        /// Already said; nothing more until `reset()`.
        case done
    }

    /// Failed starts so far, capped one past the retries.
    private(set) var attempts = 0

    /// What to do after another failed start.
    mutating func next() -> Step {
        defer { attempts = min(attempts + 1, Self.delays.count + 1) }
        if attempts < Self.delays.count { return .retry(after: Self.delays[attempts]) }
        return attempts == Self.delays.count ? .tellUser : .done
    }

    /// Starts over: after a start that worked, or Settings' Try Again.
    mutating func reset() {
        attempts = 0
    }
}
