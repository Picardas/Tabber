import Dispatch

/// `Duration` turned into the plain numbers some APIs take, at the call: `poll`'s milliseconds,
/// Accessibility's seconds and Dispatch's intervals. Timeouts and deadlines stay `Duration`s
/// everywhere else, so one unit is used throughout.
nonisolated extension Duration {
    /// Whole milliseconds, rounded toward zero: for `poll`, and for the log.
    var wholeMilliseconds: Int64 {
        Int64((self / .milliseconds(1)).rounded(.towardZero))
    }

    /// Seconds as a floating-point number (`AXUIElementSetMessagingTimeout` takes a `Float`).
    var inSeconds: Double {
        self / .seconds(1)
    }

    /// The same interval for Dispatch's waits and timers, to the nanosecond.
    var dispatchInterval: DispatchTimeInterval {
        .nanoseconds(Int(components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000))
    }
}
