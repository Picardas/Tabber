
/// When Settings opens by itself (Tabber has no menu bar item, so this is how
/// it says something). Never for a choice the user made, and once per macOS
/// version for an untested one, so it doesn't take focus at every login.
nonisolated enum SettingsAutoOpen {
    static func shouldOpen(firstLaunch: Bool, status: ShortcutStatus, notifiedUntestedMajor: Int?) -> Bool {
        if firstLaunch { return true }
        switch status {
        // Unprotected is retried first; the app delegate opens Settings once that gives up.
        case .starting, .owned, .switchedOff, .unprotected: return false
        // Tabber kept ⌘⇥ because macOS's switcher wouldn't turn back on: crash protection is gone.
        case .takenElsewhere, .safeMode, .restoreFailed: return true
        case let .untested(major): return notifiedUntestedMajor != major
        }
    }
}
