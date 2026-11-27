/// What the scroll tap's callback does with an event, pure so every case is tested:
/// a scroll is swallowed only while the session wants scrolls **and** ⌘ reads as down, read from the window
/// server's combined state on the tap's own thread, as the session reads it, so the two can't disagree. So
/// a main thread that stalls mid-session can't hold scrolling system-wide: once ⌘ is up, scrolls go where
/// they would, whatever the main thread hasn't caught up with yet.
nonisolated enum ScrollTapDecision: Sendable, Equatable {
    /// Taken for the switcher, not passed on.
    case swallow
    /// Passed on, as if there were no tap.
    case pass
    /// The system turned the tap off: turn it back on (and pass the notice on).
    case reenable
    /// The system turned the tap off too many times in a row: tear it down.
    case trip

    /// Circuit breaker for repeated tap disables within a short window.
    struct Breaker: Sendable, Equatable {
        /// This many disables within `window` trip the breaker.
        static let limit = 3
        /// Disables within this window count together.
        static let window: Duration = .seconds(5)

        private var disables: [ContinuousClock.Instant] = []

        init() {}

        /// Records a system disable at `now` and returns whether the breaker tripped.
        mutating func recordDisable(at now: ContinuousClock.Instant = .now) -> Bool {
            disables = disables.filter { now - $0 < Self.window && $0 <= now }
            disables.append(now)
            return disables.count >= Self.limit
        }

        mutating func reset() {
            disables.removeAll()
        }
    }

    /// The kind of event the tap was given.
    enum Event: Sendable, Equatable {
        case scroll
        /// `.tapDisabledByTimeout` or `.tapDisabledByUserInput`.
        case tapDisabled
        case other
    }

    /// `commandDown` is asked only for a scroll while wanted, so nothing else reads the state.
    static func decide(_ event: Event, wanted: Bool, breaker: inout Breaker,
                       now: ContinuousClock.Instant = .now, commandDown: () -> Bool) -> ScrollTapDecision {
        switch event {
        case .scroll:
            return wanted && commandDown() ? .swallow : .pass
        case .tapDisabled:
            guard wanted else { return .pass }
            return breaker.recordDisable(at: now) ? .trip : .reenable
        case .other:
            return .pass
        }
    }

    /// `commandDown` is asked only for a scroll while wanted, so nothing else reads the state.
    static func decide(_ event: Event, wanted: Bool, commandDown: () -> Bool) -> ScrollTapDecision {
        var breaker = Breaker()
        return decide(event, wanted: wanted, breaker: &breaker, commandDown: commandDown)
    }
}
