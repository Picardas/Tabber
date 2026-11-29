/// Letting go of ⌘⇥ for the system switcher (`SwitcherController`'s give-back and Pause), after each
/// try at turning it back on. Tabber's hot key goes only once the system switcher's restore has
/// worked, so ⌘⇥ is never left with neither; while it hasn't, Tabber keeps answering ⌘⇥ (without
/// TabberGuard: a press is left to the system switcher whenever it reads on, so the two never both
/// answer) and tries again (`HandBackRetry`). Pure, so every case is unit-tested.
nonisolated enum HandBack {
    /// A step after one restore, in order.
    enum Step: Equatable, Sendable {
        /// Let go of Tabber's ⌘⇥ hot key: the system switcher is back.
        case unregister
        /// End TabberGuard. With `quit` nothing is left for it to restore; without, its EOF restores
        /// (hot key 27, or a second try at ⌘⇥ from its own process).
        case stopGuard(quit: Bool)
        /// The hand-back is done: the final status, reported to the owner.
        case finish
        /// Keep the hot key, say `.restoreFailed`, and try again later.
        case keepAnswering
        /// The first failure only: Settings opens to say so.
        case tellUser
    }

    /// `holdsHotKey`: Tabber's ⌘⇥ hot key is registered. Without it (Pause while ⌘⇥ wasn't Tabber's)
    /// there's nothing to keep answering with, so a failed restore is left to TabberGuard's EOF, as before.
    static func steps(restore: NativeSwitcherRestore, retrying: Bool, holdsHotKey: Bool) -> [Step] {
        if restore.shortcutBack { return [.unregister, .stopGuard(quit: restore.everythingBack), .finish] }
        guard holdsHotKey else { return [.unregister, .stopGuard(quit: false), .finish] }
        return retrying ? [.keepAnswering] : [.stopGuard(quit: false), .keepAnswering, .tellUser]
    }

    /// When a scheduled retry runs.
    enum RetryTiming: Equatable, Sendable {
        case now
        /// A session is open: turning the system switcher on would let it answer the session's own
        /// ⌘⇥ presses too, so the retry waits for the session to end.
        case afterSession
    }

    static func retryTiming(sessionActive: Bool) -> RetryTiming {
        sessionActive ? .afterSession : .now
    }

    /// Whether a restore that failed at launch (⌘⇥ left off by the last run) may be tried again
    /// now: only while ⌘⇥ isn't Tabber's. Once Tabber owns it the marker is its own live one, and a
    /// restore would turn the system switcher on under Tabber's hot key; a pending hand-back
    /// (`.restoreFailed`) retries by itself; and a start under way may take ⌘⇥ yet.
    static func retriesLaunchRestore(status: ShortcutStatus) -> Bool {
        switch status {
        case .switchedOff, .untested, .safeMode, .unprotected, .takenElsewhere: true
        case .starting, .owned, .restoreFailed: false
        }
    }
}
