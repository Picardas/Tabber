/// What the read-ahead after a session does (`SwitcherController.warmWindowDetails`), pure so it's tested:
/// - nothing while a session is open: a read under way could make that ⌘⇥ fall back to the last good one;
/// - the spaces read only when the last good one is older than `spacesFreshness` (or there's none, as after
///   a desktop change, which forgets it): the session's own read has just been made otherwise.
/// The Accessibility read-ahead keeps its own rules (apps read in the last 20 s are skipped).
nonisolated enum ReadAheadPlan {
    /// A spaces read this recent makes the read-ahead's own one pointless.
    static let spacesFreshness: Duration = .seconds(2)

    /// Whether a read-ahead runs at all.
    static func runs(sessionActive: Bool) -> Bool { !sessionActive }

    /// Whether it reads the spaces: wanted, available, and the last good read stale or gone.
    static func readsSpaces(wanted: Bool, available: Bool, lastGoodAge: Duration?) -> Bool {
        guard wanted, available else { return false }
        guard let lastGoodAge else { return true }
        return lastGoodAge >= spacesFreshness
    }
}
