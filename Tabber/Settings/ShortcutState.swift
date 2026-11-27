import Observation

/// Whether Tabber has ⌘⇥, shared with Settings so its message stays current
/// while it's open, and the way Settings asks to try taking ⌘⇥ again.
@Observable final class ShortcutState {
    /// `.starting` until the first attempt to take ⌘⇥ has a result, so nothing is
    /// claimed before then.
    var status: ShortcutStatus = .starting
    /// Set by the app delegate: forgets recent crashes and tries again. Not observed:
    /// views call it, they don't show it.
    @ObservationIgnored var retry: () -> Void = {}
    /// Set by the app delegate: pauses or resumes taking ⌘⇥ (`PrefKey.disableTakeover`).
    @ObservationIgnored var setPaused: (Bool) -> Void = { _ in }
}
