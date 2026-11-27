
/// Where a user window is, as far as Tabber can tell.
nonisolated enum WindowState: Sendable, Equatable, CaseIterable {
    /// Ordered in on a desktop being shown.
    case visible
    /// In the Dock, minimized.
    case minimized
    /// On a desktop that isn't being shown.
    case otherDesktop
    /// On a full-screen app's own space, not being shown.
    case fullScreen
    /// Its app is hidden.
    case hidden
    /// Off screen, and minimized or on another desktop: without the window
    /// server's spaces the two can't be told apart.
    case offscreenUnknown
    /// A window the app keeps but never shows (in no space).
    case helper
}
