/// What one restore of the system switcher's hot keys achieved (`NativeSwitcher.restoreReport`):
/// ⌘⇥ and ⌘⇧⇥ (hot keys 1 and 2), and "Move focus to next window" (27), told apart, so giving ⌘⇥
/// back depends only on ⌘⇥'s own restore.
nonisolated struct NativeSwitcherRestore: Equatable, Sendable {
    /// Hot keys 1 and 2: their marker is gone, so every enable call worked (or none was needed).
    var shortcutBack: Bool
    /// Hot key 27: its marker is gone.
    var windowCycleBack: Bool

    /// Nothing is left for TabberGuard to restore: it may be told it's a clean quit.
    var everythingBack: Bool { shortcutBack && windowCycleBack }
}
