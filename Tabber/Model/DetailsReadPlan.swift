/// When ⌘⇥'s Accessibility read starts. Whether it's needed (`VisibilityPolicy.detailsRead`)
/// depends on the window server's spaces read (up to 30 ms), so rather than wait for that, it
/// starts alongside, on a guess from whether the spaces reader can run at all, and the guess
/// is checked once the spaces read is back. A wrong guess costs only that wait, never a
/// different list: a read that turns out unneeded is ignored, and a needed one that wasn't
/// started runs then.
nonisolated enum DetailsReadPlan {
    /// What to do once the spaces read is back.
    enum Resolution: Equatable, Sendable {
        /// Nothing is needed; a read already started is ignored.
        case none
        /// The read started is the one needed: wait for it.
        case useStarted
        /// The read needed wasn't started: run it now (after any other one started ends).
        case readNow(DetailsRead)
    }

    /// The read to start before the spaces read: the one needed if spaces come back
    /// whenever they can be asked for. `spacesAvailable` is whether they'll be asked
    /// for (`wantsSpaces`) and the reader can run (`WindowSpaces.isAvailable`).
    static func predicted(_ policy: VisibilityPolicy, spacesAvailable: Bool) -> DetailsRead {
        policy.detailsRead(hasSpaces: spacesAvailable)
    }

    /// Checks the guess against what the spaces read turned out to need.
    static func resolve(started: DetailsRead, needed: DetailsRead) -> Resolution {
        if needed == .none { return .none }
        return started == needed ? .useStarted : .readNow(needed)
    }
}
