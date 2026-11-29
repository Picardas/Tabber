/// When Tabber tries again to turn the system switcher back on while it keeps ⌘⇥ for it
/// (`HandBack`, `ShortcutStatus.restoreFailed`): soon at first, then every five minutes. It never
/// gives up: until a restore works Tabber is the only switcher, and a try is two enable calls.
/// Try Again starts it over.
nonisolated struct HandBackRetry: Equatable, Sendable {
    /// Seconds before each retry; the last repeats for good.
    static let delays: [Double] = [1, 2, 4, 8, 16, 32, 60, 120, 300]

    /// Retries scheduled so far.
    private(set) var attempts = 0

    /// Seconds before the next retry.
    mutating func next() -> Double {
        defer { attempts += 1 }
        return Self.delays[min(attempts, Self.delays.count - 1)]
    }

    /// Starts over: Try Again, or a new hand-back.
    mutating func reset() {
        attempts = 0
    }
}
